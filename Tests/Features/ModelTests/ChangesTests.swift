import Foundation
import Store
import Testing

@testable import Model

struct ChangesTests {
    @Test func `Deleting a gist removes it from GitHub, or only from here if it never got there`() async throws {
        let phone = try await Phone(autosave: false) {
            $0.addGist(id: "a", description: "First", files: ["README.md": "One"])
            $0.addGist(id: "b", description: "Second", files: ["README.md": "Two"])
        }
        await phone.launch()
        let a = try await phone.open(.gist(id: "a"))
        try await phone.type("One, typed", in: a)
        try await phone.delete(row: "a")
        #expect(phone.github.requests.filter { $0.hasPrefix("DELETE") } == ["DELETE /gists/a"])
        #expect(phone.github.gists.map(\.id) == ["b"])
        #expect(phone.rows.map(\.id) == ["b"])
        #expect(phone.onScreen == nil)

        phone.goOffline()
        let new = try await phone.open(.new)
        try await phone.type("# Draft\n\nNever published", in: new)
        try await phone.delete(row: try #require(phone.rows.first { $0.id != "b" }).id)
        #expect(phone.onScreen == nil)
        #expect(phone.rows.map(\.id) == ["b"])
        await phone.relaunch()
        #expect(phone.rows.map(\.id) == ["b"])
        #expect(phone.onScreen == nil)
        phone.goOnline()
        await phone.returnToApp()
        #expect(phone.publishes.isEmpty)
    }

    @Test func `Deleting a day removes just that day, and the gist with its last day`() async throws {
        let today = DailyNote.Day().filename
        let phone = try await Phone {
            $0.addGist(
                id: "d", description: DailyNote.gistDescription,
                files: [today: "Today's words", "2026-10-23.md": "The alpha day", "2026-10-24.md": "The beta day"])
        }
        await phone.launch()
        try await phone.open(row: "d/2026-10-24.md")
        #expect(phone.onScreen == "The beta day")
        try await phone.open(row: "d/2026-10-23.md")
        #expect(phone.onScreen == "The alpha day")
        try await phone.open(.gist(id: "d", filename: "2026-10-24.md"))
        #expect(phone.model.state.selectedID == "d/2026-10-24.md")
        #expect(try phone.deletion(row: "d/2026-10-24.md") == .file(gistID: "d", filename: "2026-10-24.md"))
        try await phone.delete(row: "d/2026-10-24.md")
        #expect(phone.onScreen == nil)
        #expect(phone.onGitHub("d", "2026-10-24.md") == nil)
        #expect(phone.onGitHub("d", "2026-10-23.md") == "The alpha day")

        // Today closes when I delete it, and stays gone until I open it again.
        try await phone.open(.today())
        try await phone.delete(row: "d/\(today)")
        #expect(phone.onScreen == nil)
        #expect(phone.onGitHub("d", today) == nil)
        await phone.returnToApp()
        #expect(phone.days == ["d/2026-10-23.md"])
        let fresh = try await phone.open(.today())
        #expect(phone.onScreen == "# \(today.dropLast(3))\n\n")
        await phone.leave(fresh)

        try await phone.delete(row: "d/2026-10-23.md")
        #expect(phone.github.gists.isEmpty)
        #expect(phone.days.isEmpty)
    }

    @Test func `A deleted note leaves at once and never publishes, and comes back if GitHub refuses`() async throws {
        let phone = try await Phone(autosave: false) {
            $0.addGist(id: "a", description: "First", files: ["README.md": "One"])
        }
        await phone.launch()
        let new = try await phone.open(.new)
        try await phone.type("Never published", in: new)
        let gate = phone.fixture.hold("GET /gists/a")
        phone.model.perform(.delete(try phone.deletion(row: "a")), titled: "Couldn’t Delete “First”")
        #expect(phone.row("a") == nil)

        // The open note closes, and leaving it as it waits its turn doesn't publish it first.
        phone.model.perform(.delete(try #require(new.deletion)), titled: "Couldn’t Delete")
        #expect(phone.onScreen == nil)
        Task { await new.leave() }

        try await gate.arrival()
        phone.fixture.fail("DELETE /gists/a")
        await phone.model.refresh()
        #expect(phone.row("a") == nil)
        gate.open()
        await phone.waitForChanges()
        #expect(phone.model.failure?.title == "Couldn’t Delete “First”")
        #expect(phone.rows.map(\.id) == ["a"])
        #expect(phone.publishes.isEmpty)
    }

    @Test func `A rename, pin, archive, star or tag edit shows at once, and rolls back if refused`() async throws {
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        let phone = try await Phone {
            $0.addGist(id: "a", description: "First", files: ["README.md": "One"], updatedAt: earlier)
            $0.addGist(id: "old", description: "Old [Archived]", files: ["README.md": "Old"], updatedAt: earlier)
            $0.addGist(
                id: "shared", description: "Theirs", files: ["README.md": "Theirs"],
                owner: FixtureServer.someoneElse, isStarred: true)
        }
        await phone.launch()
        let a = try await phone.open(.gist(id: "a"))
        let tap = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        phone.model.perform(.rename(gistID: "a", to: "Renamed"), titled: "Couldn’t Rename “First”")
        phone.model.perform(.preferences([.setPinned(gistID: "a", pinned: true)]), titled: "Couldn’t Pin")
        phone.model.perform(
            .preferences([
                .upsertTag(id: "work", name: "Work", color: "#3b82f6"),
                .setTag(gistID: "a", tagID: "work", included: true),
            ]),
            titled: "Couldn’t Save Tags")
        phone.model.perform(.archive(gistID: "old", false), titled: "Couldn’t Unarchive")
        phone.model.perform(.star(gistID: "shared", false), titled: "Couldn’t Unstar")

        func showsEveryChange() throws {
            let row = try #require(phone.row("a"))
            #expect(row.title == "Renamed")
            #expect(a.details.title == "Renamed")
            #expect(try #require(row.updatedAt) >= tap)
            #expect(row.isPinned)
            #expect(a.details.isPinned)
            #expect(phone.model.state.tags.map(\.name) == ["Work"])
            #expect(row.tagIDs == ["work"])
            #expect(phone.row("old")?.isArchived == false)
            #expect(try #require(phone.row("old")?.updatedAt) >= tap)
            #expect(phone.row("shared") == nil)
        }
        try showsEveryChange()
        await phone.waitForChanges()
        #expect(phone.model.failure == nil)
        try showsEveryChange()

        let landed = phone.row("a")
        phone.goOffline()
        phone.model.perform(.archive(gistID: "a", true), titled: "Couldn’t Archive")
        phone.model.perform(.preferences([.deleteTag(id: "work")]), titled: "Couldn’t Save Tags")
        #expect(phone.row("a")?.isArchived == true)
        #expect(a.details.isArchived)
        #expect(phone.model.state.tags.isEmpty)
        #expect(phone.row("a")?.tagIDs.isEmpty == true)

        await phone.waitForChanges()
        #expect(phone.model.failure?.title == "Couldn’t Save Tags")
        #expect(phone.row("a") == landed)
        #expect(phone.model.state.tags.map(\.name) == ["Work"])
    }

    @Test func `Renaming a file keeps its draft, and someone else's gist is read only`() async throws {
        let phone = try await Phone(autosave: false) {
            $0.addGist(id: "a", description: "First", files: ["README.md": "One"])
            $0.addGist(
                id: "shared", description: "Theirs", files: ["README.md": "Theirs"],
                owner: FixtureServer.someoneElse, isStarred: true)
        }
        await phone.launch()
        let fileEditor = try await phone.open(.gist(id: "a"))
        try await phone.type("Mine", in: fileEditor)
        try await phone.rename("a", "README.md", to: "Notes.md")
        #expect(fileEditor.editor.document.text == "Mine")
        await phone.leave(fileEditor)
        #expect(phone.onGitHub("a", "Notes.md") == "Mine")
        #expect(phone.onGitHub("a", "README.md") == nil)

        let shared = try await phone.open(.gist(id: "shared"))
        #expect(!shared.details.isOwned)
        #expect(!shared.editor.isEditable)
        #expect(phone.model.deletion(forRow: "shared") == nil)
    }
}
