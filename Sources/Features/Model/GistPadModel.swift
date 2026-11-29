import Foundation
import Screens
import OSLog
import Observation
import Store

@Observable
public final class GistPadModel {
    public let state = LibraryState()
    public internal(set) var account: GistPadAccount?
    /// Whether you're signing in, loading, refreshing or signing out. Links wait for loading, not for GitHub.
    public internal(set) var phase: Phase = .loading
    /// Why the list couldn't read GitHub, until a refresh gets through.
    public internal(set) var refreshFailure: Failure?
    /// The file you have open, which stays open behind the library until another replaces it.
    var presented: GistFileEditor?
    /// The file opening in the detail column, until it's presented or fails.
    public internal(set) var opening: Opening?
    public internal(set) var drafts: [GistFileDraft] = []
    public internal(set) var gistCache: GistCache?
    var isCreating = false
    /// The one failure the app shows in an alert, such as a failed open or change.
    public var failure: Failure?
    /// The files opened this session, by draft. Returning to one keeps its caret, scroll and undo.
    public internal(set) var editors: [UUID: GistFileEditor] = [:]
    /// Autosave runs only while the app is in the foreground.
    public internal(set) var isForeground = false
    /// The deletes, renames, pins, archives, stars and tag edits you tapped that GitHub or Supabase hasn't confirmed, in order.
    var pending: [(change: PendingChange, at: Date)] = []

    /// The gist each new gist or day published into, by draft, so deleting one you confirmed while it
    /// published removes it there too.
    @ObservationIgnored var publishedGistIDs: [UUID: String] = [:]
    @ObservationIgnored let accountStore: GistPadAccountStore
    @ObservationIgnored let draftStore: GistFileDraftStore
    /// Where this iPhone remembers the file each account last had open.
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let writes = SerialQueue()
    @ObservationIgnored let changes = SerialQueue()
    @ObservationIgnored var libraryRequest = UUID()
    @ObservationIgnored var refreshedAt: Date?
    @ObservationIgnored var fileRequest = UUID()
    @ObservationIgnored let logger = Logger(
        subsystem: "dev.gistpad.GistPad", category: "Library")

    public init(
        accounts: GistPadAccountStore, drafts: GistFileDraftStore, defaults: UserDefaults = .standard
    ) {
        accountStore = accounts
        draftStore = drafts
        self.defaults = defaults
    }

    /// GitHub as the account sees it.
    func client(accountID: UUID) -> GitHubClient { accountStore.githubClient(accountID: accountID) }

    /// A gist as GitHub has it now, which the cache then keeps.
    func gist(id: String, accountID: UUID) async throws -> Gist {
        let gist = try await client(accountID: accountID).gist(id: id)
        try updateCache(accountID) { $0.update(gist) }
        return gist
    }

    /// A file's text from the cache when it's current, otherwise from GitHub, which then caches it.
    /// Nil when the gist has no such file.
    public func text(of filename: String, in gist: Gist, accountID: UUID) async throws -> String? {
        guard gist.files[filename] != nil else { return nil }
        if let cached = try cache(accountID)?.currentText(of: filename, in: gist) { return cached }
        // GitHub lists a gist without its revision, so read the gist to know which text this is.
        let read = gist.revision == nil ? try await self.gist(id: gist.id, accountID: accountID) : gist
        let text = try await client(accountID: accountID).content(gist: read, filename: filename)
        try updateCache(accountID) { $0.store(text, of: filename, in: read) }
        return text
    }

    /// The account's cache: the one in memory for the signed-in account, otherwise as saved.
    func cache(_ accountID: UUID) throws -> GistCache? {
        if let gistCache, gistCache.accountID == accountID { return gistCache }
        return try GistCache.load(accountID: accountID, from: draftStore.modelContainer)
    }

    /// Changes the account's cache and saves it, once the account has one.
    func updateCache(_ accountID: UUID, _ change: (inout GistCache) -> Void) throws {
        guard var cache = try cache(accountID) else { return }
        change(&cache)
        try save(cache)
    }

    /// Keeps GitHub's copy of a file, which is never wrong to cache.
    func cache(_ github: (gist: Gist, content: String?), filename: String, accountID: UUID) throws {
        try updateCache(accountID) { cache in
            cache.update(github.gist)
            if let content = github.content { cache.store(content, of: filename, in: github.gist) }
        }
    }

    func save(_ cache: GistCache) throws {
        try cache.save(to: draftStore.modelContainer)
        if account?.id == cache.accountID { gistCache = cache }
    }

    /// Runs one write to GitHub or the drafts at a time, so a publish, a new day and a rename never
    /// interleave.
    func serially<Value>(_ write: () async throws -> Value) async throws -> Value {
        try await writes.run {
            try Task.checkCancellation()
            return try await write()
        }
    }

    func updateRow(for draft: GistFileDraft) {
        let gist = gistCache?.gists.first { $0.id == draft.gistID }
        let isDaily = gist?.isDailyNote == true
            || draft.newGistName == DailyNote.gistDescription
        if isDaily, DailyNote.date(filename: draft.filename) == nil { return }
        if let gist, !gist.isDailyNote, draft.filename != gist.defaultFilename { return }
        let rowID =
            if let gist, gist.isDailyNote, owns(gist) {
                "\(gist.id)/\(draft.filename)"
            } else { gist?.id ?? draft.id.uuidString }
        guard let index = state.gists.firstIndex(where: { $0.id == rowID }) else {
            projectLibrary()
            return
        }
        if state.gists[index].gistID == nil {
            state.gists[index].updatedAt = draft.editedAt
        }
        Self.updateLibraryContent(&state.gists[index], text: draft.text)
    }

    private static func updateLibraryContent(_ item: inout GistItem, text: String?) {
        if item.isDailyNote {
            item.progress = text.map(TaskProgress.init(markdown:))
            item.isOverdue = item.dailyDate.map {
                $0 < Calendar.current.startOfDay(for: .now) && (item.progress?.remaining ?? 0) > 0
            } ?? false
        }
    }

    func reloadLocalState(accountID: UUID) async throws {
        let stored = try await draftStore.drafts(accountID: accountID)
        let cache = try cache(accountID)
        guard account?.id == accountID else { return }
        drafts = stored
        gistCache = cache
        projectLibrary()
        updateToday()
    }

    /// The account's preferences, with any pending pin or tag changes applied in order.
    public var preferences: GistPadPreferences? {
        guard let account else { return nil }
        let changes = pending.flatMap { entry -> [GistPadPreferences.Change] in
            if case .preferences(let changes) = entry.change { changes } else { [] }
        }
        return changes.isEmpty ? account.preferences : account.preferences.applying(changes)
    }

    func projectLibrary() {
        guard let preferences else { return }
        let contents = Self.libraryContents(
            owned: gistCache?.owned ?? [], starred: gistCache?.starred ?? [],
            preferences: preferences, drafts: drafts, cached: gistCache, pending: applyingPending)
        state.replace(
            gists: contents.gists, tags: contents.tags, dailyNoteCount: contents.dailyNoteCount,
            known: gistCache != nil)
        // A note opened before GitHub's list arrives sits under its draft's row until the gist's row
        // replaces it, so keep it selected under the new row.
        guard opening == nil, let selected = state.selectedID,
            !state.gists.contains(where: { $0.id == selected }), let file = presented?.file
        else { return }
        state.selectedID = rowID(for: file)
    }

    /// The notes and pages a gist shows, with any this iPhone has that GitHub doesn't yet.
    private static func filenames(of gist: Gist, drafts: [GistFileDraft]) -> [String] {
        Set(gist.documentFilenames + drafts.filter { $0.gistID == gist.id }.map(\.filename)).sorted()
    }

    /// Keeps a gist's comment count current in the library once its conversation loads.
    public func recordCommentCount(accountID: UUID, gistID: String, total: Int) {
        guard account?.id == accountID, phase != .signingOut,
            var cache = gistCache, cache.gists.first(where: { $0.id == gistID })?.isDailyNote == false
        else { return }
        cache.setCommentCount(total, gistID: gistID)
        gistCache = cache
        projectLibrary()
    }

    /// A gist belongs to the signed-in account when its owner is the account's GitHub user, which
    /// holds across login renames.
    func owns(_ gist: Gist) -> Bool {
        gist.owner?.id != nil && gist.owner?.id == account?.github.id
    }

    /// A file's header and actions, read from its gist, the account's preferences and the drafts on
    /// this iPhone, so it's always current.
    func details(for file: GistFile) -> GistDetails {
        let title =
            file.gist?.displayName
            ?? file.draft?.newGistName
            ?? String(localized: "Untitled")
        guard let gist = file.gist, let account, account.id == file.accountID, let preferences else {
            return GistDetails(
                title: title, filenames: [file.filename], filename: file.filename,
                isDailyNote: file.gist?.isDailyNote ?? (file.draft?.newGistName == DailyNote.gistDescription))
        }
        var details = GistDetails(
            title: title, filenames: Self.filenames(of: gist, drafts: drafts), filename: file.filename,
            isOwned: owns(gist),
            isPinned: preferences.pinnedGists.contains(gist.id),
            isStarred: gistCache?.starred.contains(where: { $0.id == gist.id }) ?? false,
            isArchived: gist.isArchived, isDailyNote: gist.isDailyNote,
            commentCount: gist.isDailyNote ? nil : gist.commentCount,
            shareURL: file.isDeletedOnGitHub ? nil : gist.shareURL(filename: file.filename))
        for (change, _) in pending {
            switch change {
            case .rename(gist.id, let title): details.title = title
            case .archive(gist.id, let archived): details.isArchived = archived
            case .star(gist.id, let starred): details.isStarred = starred
            default: break
            }
        }
        return details
    }

    static func libraryContents(
        owned: [Gist], starred: [Gist], preferences: GistPadPreferences, drafts: [GistFileDraft] = [],
        cached: GistCache? = nil, pending: (GistItem) -> GistItem? = { $0 }
    )
        -> (gists: [GistItem], tags: [Tag], dailyNoteCount: Int?)
    {
        let ownedIDs = Set(owned.map(\.id))
        let starredIDs = Set(starred.map(\.id))
        var unique: [String: Gist] = [:]
        for gist in owned + starred {
            if let existing = unique[gist.id], existing.updatedAt > gist.updatedAt { continue }
            unique[gist.id] = gist
        }
        var items = unique.values.flatMap { gist -> [GistItem] in
            let gistDrafts = drafts.filter { $0.gistID == gist.id }
            let fileCount = filenames(of: gist, drafts: gistDrafts).count
            let days: [(filename: String, date: Date)?]
            if gist.isDailyNote, ownedIDs.contains(gist.id) {
                days = Set(gist.files.keys).union(gistDrafts.map(\.filename)).compactMap { filename in
                    DailyNote.date(filename: filename).map { (filename: filename, date: $0) }
                }.map(Optional.some)
            } else {
                days = [nil]
            }
            return days.map { day in
                var item = GistItem(
                    id: day.map { "\(gist.id)/\($0.filename)" } ?? gist.id,
                    title: day.map { Gist.File.displayName($0.filename) } ?? gist.displayName,
                    updatedAt: gist.updatedAt, gistID: gist.id,
                    owner: gist.owner?.login, isOwned: ownedIDs.contains(gist.id),
                    isSecret: !gist.isPublic, isPinned: preferences.pinnedGists.contains(gist.id),
                    isStarred: starredIDs.contains(gist.id), isArchived: gist.isArchived,
                    isDailyNote: gist.isDailyNote, tagIDs: Set(preferences.gistTags[gist.id] ?? []),
                    filename: day?.filename,
                    dailyDate: day?.date,
                    fileCount: fileCount,
                    commentCount: gist.isDailyNote ? nil : gist.commentCount
                )
                // Only daily rows read file content, for their task progress.
                if gist.isDailyNote {
                    let filename = day?.filename ?? DailyNote.filename()
                    let inline = gist.files[filename].flatMap {
                        $0.truncated == true ? nil : $0.content
                    }
                    updateLibraryContent(
                        &item,
                        text: gistDrafts.first { $0.filename == filename }?.text
                            ?? cached?.version(of: filename, gistID: gist.id)?.text ?? inline)
                }
                return item
            }
        }
        items += drafts.filter { $0.gistID.map { unique[$0] == nil } ?? true }.compactMap { draft in
            let daily = draft.newGistName == DailyNote.gistDescription
            let day = daily ? DailyNote.date(filename: draft.filename) : nil
            if daily, day == nil { return nil }
            // A copy of a gist deleted on GitHub goes by its file's name.
            let title =
                daily || draft.newGistName == nil && draft.gistID != nil
                ? Gist.File.displayName(draft.filename)
                : draft.newGistName ?? String(localized: "Untitled")
            var item = GistItem(
                id: draft.id.uuidString, title: title,
                updatedAt: draft.editedAt, isDeletedOnGitHub: draft.gistID != nil,
                isSecret: true, isDailyNote: daily, filename: draft.filename,
                dailyDate: day)
            updateLibraryContent(&item, text: draft.text)
            return item
        }
        items = items.compactMap(pending)
        let hasIncompleteDaily = unique.values.contains {
            ownedIDs.contains($0.id) && $0.isDailyNote && $0.truncated == true
        }
        return (
            gists: items.sorted {
                if $0.updatedAt != $1.updatedAt {
                    return ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
                }
                return $0.id < $1.id
            },
            tags: preferences.tags.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            dailyNoteCount: hasIncompleteDaily ? nil : items.filter {
                $0.isDailyNote && $0.isOwned && $0.dailyDate != nil
            }.count
        )
    }

    func report(_ error: any Error, operation: String) {
        logger.error(
            "Library \(operation, privacy: .public) failed: \(String(reflecting: type(of: error)), privacy: .public)"
        )
    }
}

/// Runs work one at a time, in the order it arrives.
final class SerialQueue {
    private var isRunning = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<Value>(_ work: () async throws -> Value) async throws -> Value {
        if isRunning {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            isRunning = true
        }
        defer {
            if waiting.isEmpty { isRunning = false } else { waiting.removeFirst().resume() }
        }
        return try await work()
    }
}
