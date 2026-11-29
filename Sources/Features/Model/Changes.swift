import Foundation
import Screens
import Store

// Starring, pinning, renaming and deleting go to GitHub one at a time, after the notes they touch
// are saved on this iPhone.

/// What deleting a row or an open file removes.
public enum Deletion: Equatable, Sendable {
    /// A gist that's only on this iPhone, or a recovered copy of a file.
    case localCopy(GistFileDraft)
    /// One day of the daily notes gist.
    case file(gistID: String, filename: String)
    case gist(id: String)

    func removes(_ file: GistFile) -> Bool {
        switch self {
        case .localCopy(let draft): file.id == draft.id
        case .file(let gistID, let filename): file.gistID == gistID && file.filename == filename
        case .gist(let id): file.gistID == id
        }
    }

    /// Whether this removes `row`, including the row a new note moves to once it publishes.
    func removes(_ row: GistItem, publishedGistIDs: [UUID: String]) -> Bool {
        switch self {
        case .localCopy(let draft):
            row.id == draft.id.uuidString
                || row.gistID != nil && row.gistID == publishedGistIDs[draft.id]
                    && (row.filename ?? draft.filename) == draft.filename
        case .file(let gistID, let filename): row.gistID == gistID && row.filename == filename
        case .gist(let id): row.gistID == id
        }
    }
}

/// A change the Library and the open gist show at once, before GitHub or Supabase has it.
public enum PendingChange: Equatable, Sendable {
    case delete(Deletion)
    case rename(gistID: String, to: String)
    case archive(gistID: String, Bool)
    case star(gistID: String, Bool)
    case preferences([GistPadPreferences.Change])
}

public enum ChangeError: Error, Equatable {
    case invalidTitle
    case invalidFilename
    case filenameExists
    case publicationInProgress
    case staleReview
    case notSaved
}

extension ChangeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidTitle: String(localized: "Give this gist a name.")
        case .invalidFilename:
            String(localized: "Enter a Markdown filename ending in .md, without a slash.")
        case .filenameExists: String(localized: "This gist already has a file with that name.")
        case .publicationInProgress: String(localized: "You can change this after this gist publishes.")
        case .staleReview:
            String(localized: "Your draft changed while this review was open. Review the latest draft.")
        case .notSaved:
            String(
                localized:
                    "Your latest changes couldn’t be saved on this iPhone. Keep this file open and try again."
            )
        }
    }
}

extension GistPadModel {
    /// What deleting a row removes. Rows the account doesn't own can't be deleted.
    public func deletion(forRow rowID: String) -> Deletion? {
        guard account != nil else { return nil }
        if let draft = draft(forRow: rowID),
            draft.gistID.flatMap({ gistID in gistCache?.gists.contains(where: { $0.id == gistID }) }) != true
        {
            return .localCopy(draft)
        }
        guard case .gist(let gistID, let filename) = request(forRow: rowID),
            let gist = gistCache?.owned.first(where: { $0.id == gistID })
        else { return nil }
        if gist.isDailyNote, let filename { return .file(gistID: gist.id, filename: filename) }
        return .gist(id: gist.id)
    }

    /// Saves pins, tags, the accent color and settings with your account.
    public func updatePreferences(_ changes: [GistPadPreferences.Change]) async throws {
        try await change { account in
            let updated = try await serially {
                try await accountStore.update(changes, accountID: account.id)
            }
            self.account = updated
            for fileEditor in editors.values { try await fileEditor.refreshMetadata() }
        }
    }

    func setStarred(_ starred: Bool, gistID: String) async throws {
        try await change { account in
            let github = client(accountID: account.id)
            let gist = try await serially {
                let gist = try await github.gist(id: gistID)
                try await github.setStarred(starred, id: gistID)
                return gist
            }
            try await update(gist, starred: starred)
        }
    }

    func setArchived(_ archived: Bool, gistID: String) async throws {
        try await change { account in
            try await update(
                try await serially {
                    let (github, gist) = try await ownedGist(gistID, account: account)
                    return try await github.setArchived(archived, gist: gist)
                })
        }
    }

    /// Renames a file's gist: on GitHub once it has one, else the new gist you're writing.
    public func rename(_ draft: GistFileDraft, to title: String) async throws {
        if let gistID = draft.gistID { return try await rename(gistID: gistID, to: title) }
        try Self.validateTitle(title)
        try await change { _ in
            let renamed = try await serially {
                guard try await draftStore.current(draft)?.sent == nil else {
                    throw ChangeError.publicationInProgress
                }
                return try await draftStore.rename(draft, newGistName: title)
            }
            present(GistFile(draft: renamed, gist: nil))
            try await editors[renamed.id]?.refreshMetadata()
        }
    }

    func rename(gistID: String, to title: String) async throws {
        try Self.validateTitle(title)
        try await change { account in
            // The gist's drafts on this iPhone take its new name too.
            try await update(
                try await serially {
                    let (github, gist) = try await ownedGist(gistID, account: account)
                    let local = try await unsentDrafts(gistID: gistID, accountID: account.id)
                    let updated = try await github.updateDescription(title, gist: gist)
                    for named in local where named.newGistName != nil {
                        _ = try await draftStore.rename(named, newGistName: updated.description ?? "")
                    }
                    return updated
                })
        }
    }

    public func renameFile(_ draft: GistFileDraft, to newFilename: String) async throws {
        guard let gistID = draft.gistID else { throw ChangeError.publicationInProgress }
        let filename = draft.filename
        try Self.validateFilename(newFilename)
        try await change { account in
            let gist = try await serially {
                let (github, gist) = try await ownedGist(gistID, account: account)
                guard filename != newFilename else { return gist }
                guard gist.files[filename] != nil else { throw GitHubError.missingFile }
                let local = try await unsentDrafts(gistID: gistID, accountID: account.id)
                guard gist.files[newFilename] == nil, !local.contains(where: { $0.filename == newFilename })
                else { throw ChangeError.filenameExists }
                let updated = try await github.updateGist(
                    id: gistID, files: [filename: .rename(newFilename)])
                for draft in local where draft.filename == filename {
                    _ = try await draftStore.rename(draft, filename: newFilename)
                }
                return updated
            }
            try await update(gist, renamedFile: (filename, newFilename))
        }
    }

    /// Adds an empty Markdown file to a gist and opens it.
    public func addFile(named filename: String, to gistID: String) async throws {
        try Self.validateFilename(filename)
        try await change { account in
            let gist = try await serially {
                let (github, gist) = try await ownedGist(gistID, account: account)
                guard gist.files[filename] == nil else { throw ChangeError.filenameExists }
                let updated = try await github.updateGist(id: gistID, files: [filename: .content("")])
                try updateCache(account.id) {
                    $0.update(updated)
                    $0.store("", of: filename, in: updated)
                }
                return updated
            }
            let file = GistFile(
                accountID: account.id, gist: gist, filename: filename,
                published: GitHubVersion(text: "", revision: gist.revision))
            present(file)
            try await editors[file.id]?.refreshMetadata(gist: gist)
        }
    }

    /// Deletes what you confirmed once any publish of it settles. A copy that reached GitHub after
    /// you confirmed is deleted there too, but only its own file, because a new day can join the
    /// daily notes gist an earlier day created.
    func delete(_ deletion: Deletion) async throws {
        try await change(locking: { fileEditor in
            switch deletion {
            case .localCopy(let draft): fileEditor.file.id == draft.id
            case .file(let gistID, _), .gist(let gistID):
                fileEditor.file.gistID == gistID
                    || drafts.contains { $0.id == fileEditor.file.id && $0.gistID == gistID }
            }
        }) { account in
            switch deletion {
            case .localCopy(let confirmed):
                let draft = try await current(confirmed) ?? confirmed
                if confirmed.gistID == nil, let gistID = draft.gistID ?? publishedGistIDs[draft.id] {
                    return try await deleteFile(draft.filename, gistID: gistID, account: account)
                }
                try await serially {
                    try await draftStore.removeDrafts(accountID: draft.accountID) { $0.id == draft.id }
                }
                forget(gistID: draft.gistID, filename: draft.filename, drafts: [draft.id], accountID: account.id)
                drafts.removeAll { $0.id == draft.id }
                projectLibrary()
            case .file(let gistID, let filename):
                try await deleteFile(filename, gistID: gistID, account: account)
            case .gist(let id):
                try await serially {
                    let (github, _) = try await ownedGist(id, account: account)
                    try await github.deleteGist(id: id)
                    try updateCache(account.id) { $0.remove(gistID: id) }
                    try await draftStore.removeDrafts(accountID: account.id) { $0.gistID == id }
                }
                forgetGist(id, accountID: account.id)
            }
        }
    }

    /// Signs out once every open note is saved on this iPhone.
    public func signOut() async throws {
        try await change(locking: { _ in true }) { account in
            phase = .signingOut
            libraryRequest = UUID()
            defer { if phase == .signingOut { phase = .ready } }
            do {
                try await serially { try await accountStore.signOut(accountID: account.id) }
            } catch {
                // A sign-out that already removed this iPhone's session still signs you out here.
                if try await accountStore.connectedAccount() == nil, self.account?.id == account.id {
                    reset(to: nil)
                }
                throw error
            }
            reset(to: nil)
        }
    }

    /// Shows a change in the Library and the open gist at once, then makes it on GitHub. One that
    /// GitHub refuses is undone, with an alert titled `title` that says what didn't happen.
    public func perform(_ change: PendingChange, titled title: String) {
        let entry = (change: change, at: Date.now)
        pending.append(entry)
        projectLibrary()
        if case .delete(let deletion) = change, let file = presented?.file, deletion.removes(file) {
            presented = nil
            state.selectedID = nil
        }
        Task {
            defer {
                if let index = pending.firstIndex(where: { $0 == entry }) { pending.remove(at: index) }
                projectLibrary()
            }
            do {
                switch change {
                case .delete(let deletion): try await delete(deletion)
                case .rename(let gistID, let title): try await rename(gistID: gistID, to: title)
                case .archive(let gistID, let archived): try await setArchived(archived, gistID: gistID)
                case .star(let gistID, let starred): try await setStarred(starred, gistID: gistID)
                case .preferences(let changes): try await updatePreferences(changes)
                }
                // A list read that started before GitHub had the change would undo it.
                supersedeRefresh()
            } catch {
                failure = Failure(error, title: title)
            }
        }
    }

    /// Whether a delete you made is waiting to remove `file`.
    func isDeleting(_ file: GistFile) -> Bool {
        pending.contains { entry in
            if case .delete(let deletion) = entry.change { deletion.removes(file) } else { false }
        }
    }

    /// A row with your pending changes, or nil once one removes it.
    func applyingPending(_ row: GistItem) -> GistItem? {
        var row = row
        for (change, at) in pending {
            switch change {
            case .delete(let deletion):
                if deletion.removes(row, publishedGistIDs: publishedGistIDs) { return nil }
            case .rename(row.gistID, let title):
                // GitHub bumps updated_at on every description edit, so the row lands in its final spot once.
                row.title = title
                row.updatedAt = at
            case .archive(row.gistID, let archived):
                row.isArchived = archived
                row.updatedAt = at
            case .star(row.gistID, let starred):
                // Someone else's gist is only listed while it's starred.
                if !starred, !row.isOwned { return nil }
                row.isStarred = starred
            default: break
            }
        }
        return row
    }

    /// Runs changes one at a time, in the order they arrive, once every open note is saved on this
    /// iPhone, then reloads what's saved here. Typing pauses in the notes it `locks` until it lands.
    private func change(
        locking locks: (GistFileEditor) -> Bool = { _ in false },
        _ body: @MainActor (GistPadAccount) async throws -> Void
    ) async throws {
        try await changes.run {
            guard let account else { throw AccountError.accountChanged }
            var locked: [GistFileEditor] = []
            defer {
                for fileEditor in locked {
                    fileEditor.isLocked = false
                    fileEditor.updateEditable()
                }
            }
            do {
                for fileEditor in editors.values where locks(fileEditor) && fileEditor.details.isOwned {
                    await fileEditor.waitForPublication()
                    guard fileEditor.canEdit, !fileEditor.isPublishing else {
                        throw ChangeError.publicationInProgress
                    }
                    fileEditor.isLocked = true
                    fileEditor.updateEditable()
                    locked.append(fileEditor)
                }
                for fileEditor in editors.values {
                    guard await fileEditor.waitForLocalSave() else { throw ChangeError.notSaved }
                }
                try Task.checkCancellation()
                guard self.account?.id == account.id else {
                    throw AccountError.accountChanged
                }
                try await body(account)
                if self.account?.id == account.id { try await reloadLocalState(accountID: account.id) }
            } catch {
                report(error, operation: "change")
                throw error
            }
        }
    }

    /// Takes a gist GitHub just changed into the cache and every note open in it.
    private func update(
        _ gist: Gist, starred: Bool? = nil, renamedFile: (from: String, to: String)? = nil
    ) async throws {
        if let account {
            try updateCache(account.id) { cache in
                cache.update(gist)
                if let starred { cache.setStarred(starred, gist) }
            }
        }
        for fileEditor in editors.values where fileEditor.file.gistID == gist.id {
            try await fileEditor.refreshMetadata(
                gist: gist, filename: fileEditor.file.filename == renamedFile?.from ? renamedFile?.to : nil)
        }
    }

    /// Deletes one file. GitHub can't keep a gist without files, so the last one takes the gist.
    private func deleteFile(_ filename: String, gistID: String, account: GistPadAccount) async throws {
        let left = try await serially { () -> Gist? in
            let (github, gist) = try await ownedGist(gistID, account: account)
            if gist.files[filename] != nil, gist.files.count == 1 {
                try await github.deleteGist(id: gistID)
                try updateCache(account.id) { $0.remove(gistID: gistID) }
                try await draftStore.removeDrafts(accountID: account.id) { $0.gistID == gistID }
                return nil
            }
            // A file that's already gone from GitHub only needs its copy on this iPhone removed.
            let updated =
                gist.files[filename] == nil
                ? gist : try await github.updateGist(id: gistID, files: [filename: .delete])
            try updateCache(account.id) { $0.remove(gistID: gistID, filename: filename, updated: updated) }
            try await draftStore.removeDrafts(accountID: account.id) {
                $0.gistID == gistID && $0.filename == filename
            }
            return updated
        }
        guard let left else { return forgetGist(gistID, accountID: account.id) }
        forget(gistID: gistID, filename: filename, accountID: account.id)
        for fileEditor in editors.values where fileEditor.file.gistID == gistID {
            try await fileEditor.refreshMetadata(gist: left)
        }
    }

    private func forgetGist(_ id: String, accountID: UUID) {
        let draftIDs = Set(drafts.filter { $0.gistID == id }.map(\.id))
        forget(gistID: id, drafts: draftIDs, accountID: accountID)
        // A refresh that started before the delete would bring the gist back.
        supersedeRefresh()
    }

    /// Closes and forgets the open, opening, failed and remembered file once it's gone: `filename`
    /// in the gist, or every file of it when `filename` is nil, and the drafts in `drafts`.
    private func forget(
        gistID: String?, filename: String? = nil, drafts: Set<UUID> = [], accountID: UUID
    ) {
        func gone(_ request: Opening.Request) -> Bool {
            switch request {
            case .gist(let id, let name): id == gistID && (filename == nil || name == filename)
            case .draft(let id): drafts.contains(id)
            case .today, .new: false
            }
        }
        if let presented, gone(presented.file.request) {
            self.presented = nil
            state.selectedID = nil
        }
        if let request = opening?.request, gone(request) {
            fileRequest = UUID()
            opening = nil
        }
        if let saved = lastOpened(accountID: accountID), gone(saved) {
            defaults.removeObject(forKey: Self.lastOpenedKey(accountID))
        }
        editors = editors.filter { !gone($0.value.file.request) }
    }
}

extension GistFileEditor {
    /// What Delete on this file's screen removes, the same as its row in the list.
    public var deletion: Deletion? {
        if file.isDeletedOnGitHub || file.gistID == nil { return .localCopy(file.nextDraft) }
        guard let gist = file.gist, details.isOwned else { return nil }
        return gist.isDailyNote ? .file(gistID: gist.id, filename: file.filename) : .gist(id: gist.id)
    }
}

extension GistPadModel {
    public static func validateTitle(_ title: String) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChangeError.invalidTitle
        }
    }

    private static func validateFilename(_ filename: String) throws {
        guard !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            filename.hasSuffix(".md"), !filename.contains("/"), !filename.contains("\0")
        else { throw ChangeError.invalidFilename }
    }

    /// A gist the account owns, read fresh from GitHub before changing it.
    private func ownedGist(_ id: String, account: GistPadAccount) async throws -> (GitHubClient, Gist) {
        let github = client(accountID: account.id)
        let gist = try await github.gist(id: id)
        guard gist.owner?.id == account.github.id else { throw DraftError.readOnly }
        return (github, gist)
    }

    /// A gist's drafts on this iPhone, which a rename carries along. One that's publishing would
    /// land under the old name.
    private func unsentDrafts(gistID: String, accountID: UUID) async throws -> [GistFileDraft] {
        let local = try await draftStore.drafts(accountID: accountID).filter { $0.gistID == gistID }
        guard !local.contains(where: { $0.sent != nil }) else { throw ChangeError.publicationInProgress }
        return local
    }
}
