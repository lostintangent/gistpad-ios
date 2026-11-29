import Foundation
import Observation
import Store

// Edits publish five seconds after you stop typing, and whenever you leave a note or the app.
// A draft lives only until GitHub has its text.

extension GistPadModel {
    /// Points the open file at the gist it published to, keeping it selected under its new row.
    private func apply(published saved: GistFileDraft, gist: Gist) {
        guard var file = presented?.file,
            file.id == saved.id || (file.gist?.id == gist.id && file.filename == saved.filename),
            opening == nil, state.selectedID != nil
        else { return }
        file.gist = gist
        file.update(saved)
        state.selectedID = rowID(for: file)
        remember(.gist(id: gist.id, filename: saved.filename))
    }

    /// Coming back to the app, or launching it, publishes what's waiting, reads GitHub again when
    /// the list is stale, moves Today to the new day and checks the open file.
    public func returnToApp() async {
        isForeground = true
        await publishDrafts()
        await refreshOnReturn()
        updateCalendar()
        await activeEditor?.refresh()
    }

    /// Leaving the app saves every open file on this iPhone first, then publishes them one by one
    /// for as long as the system lets the app keep running.
    public func leaveApp(shouldContinue: @escaping @MainActor @Sendable () -> Bool = { true }) async {
        isForeground = false
        let editors = Array(editors.values)
        for fileEditor in editors { _ = await fileEditor.waitForLocalSave() }
        for fileEditor in editors {
            guard !Task.isCancelled, shouldContinue() else { return }
            await fileEditor.publish(reason: .background, shouldContinue: shouldContinue)
        }
    }

    /// Publishes each file with unpublished edits, in order, through its editor when it's open. The
    /// first offline result stops the sweep, and the next launch or return to the app retries it.
    func publishDrafts() async {
        guard let accountID = account?.id else { return }
        for draft in drafts {
            guard !Task.isCancelled else { break }
            if let fileEditor = editors[draft.id] {
                await fileEditor.publish(reason: .background)
                if case .failed(let failure) = fileEditor.status, failure.action == .tryAgain { break }
            } else {
                do { _ = try await publish(draft) } catch is URLError { break } catch {}
            }
        }
        try? await reloadLocalState(accountID: accountID)
    }

    /// Publishes the file's stored draft, and returns it as the store has it after: kept, or let go
    /// once GitHub has its text. A file you haven't typed in has nothing to publish.
    public func publish(_ draft: GistFileDraft) async throws -> GistFileDraft? {
        let accountID = draft.accountID
        guard account?.id == accountID else { throw AccountError.accountChanged }
        let github = client(accountID: accountID)
        let saved = try await serially { try await publish(draft, to: github) }
        if draft.gistID == nil, let gistID = saved?.gistID { publishedGistIDs[draft.id] = gistID }
        if account?.id == accountID {
            supersedeRefresh()
            try await reloadLocalState(accountID: accountID)
            if let saved, let gist = gistCache?.gists.first(where: { $0.id == saved.gistID }) {
                apply(published: saved, gist: gist)
            }
        }
        return saved
    }

    /// Publishes your draft as this iPhone stores it now: if GitHub has its base, its sent text or
    /// already its text, your text is sent, and anything else on GitHub is a conflict. A note you
    /// haven't typed in has nothing to publish, and typing during the publish hands over to the
    /// publish that typing schedules.
    private func publish(_ read: GistFileDraft, to github: GitHubClient) async throws -> GistFileDraft? {
        try Task.checkCancellation()
        guard var draft = try await draftStore.current(read) else { return nil }
        guard draft.conflict == nil else { return draft }
        // Sent text stays on the draft if this is cut off, so the next publish checks GitHub for it first.
        if draft.gistID == nil, let sent = draft.sent {
            draft = try await findCreatedGist(sent, for: draft, on: github)
        }
        if draft.gistID == nil, draft.newGistName == DailyNote.gistDescription {
            draft = try await joinDailyGist(draft, on: github)
        }
        if !draft.isPublished, let gistID = draft.gistID {
            draft = try await compareWithGitHub(draft, gistID: gistID, on: github)
        }
        // Newer text from the web reaches a note when it's opened, not by publishing.
        guard !draft.isPublished, draft.conflict == nil else { return draft }
        return try await send(draft, to: github)
    }

    /// Records your text as sent, then sends it. When GitHub confirms it, it becomes the base.
    private func send(_ draft: GistFileDraft, to github: GitHubClient) async throws -> GistFileDraft {
        try await draftStore.recordSent(draft)
        let gist: Gist
        if let gistID = draft.gistID {
            gist = try await github.updateGist(id: gistID, files: [draft.filename: .content(draft.text)])
        } else {
            gist = try await github.createGist(
                description: draft.newGistName ?? "", filename: draft.filename, text: draft.text)
        }
        let confirmed = try await github.content(gist: gist, filename: draft.filename)
        guard sourceEqual(confirmed, draft.text) else { throw DraftError.notConfirmed }
        try updateCache(draft.accountID) {
            $0.insert(gist)
            $0.store(confirmed, of: draft.filename, in: gist)
        }
        return try await draftStore.confirm(
            draft, gistID: draft.gistID ?? gist.id,
            base: GitHubVersion(text: confirmed, revision: gist.revision))
    }

    /// Your GitHub user, who owns the gists you can publish to.
    var ownerID: Int64 {
        get throws {
            guard let id = account?.github.id else { throw AccountError.reconnectGitHub }
            return id
        }
    }

    /// Reads GitHub's copy of the file. Sent text GitHub doesn't have is forgotten, and the store
    /// confirms the sent text or your text if GitHub has either, or raises a conflict unless GitHub
    /// still has the base.
    private func compareWithGitHub(
        _ draft: GistFileDraft, gistID: String, on github: GitHubClient
    ) async throws -> GistFileDraft {
        let latest = try await github.file(gistID: gistID, ownerID: try ownerID, filename: draft.filename)
        try cache(latest, filename: draft.filename, accountID: draft.accountID)
        var draft = draft
        if let sent = draft.sent, !sourceEqual(latest.content, sent) {
            draft = try await draftStore.forgetSent(draft)
            if draft.isPublished { return draft }
        }
        return try await draftStore.compareWithGitHub(
            draft, text: latest.content, revision: latest.gist.revision)
    }

    /// A create that was cut off may have made the gist already. It's found by its description and
    /// a same-named file with the sent bytes, so a gist is never created twice, and sent is
    /// confirmed. Otherwise sent is forgotten.
    private func findCreatedGist(
        _ sent: String, for draft: GistFileDraft, on github: GitHubClient
    ) async throws -> GistFileDraft {
        for gist in try await github.listGists()
        where (gist.description ?? "") == (draft.newGistName ?? "") && gist.files[draft.filename]?.hasSize(of: sent) == true {
            let found = try await github.file(gistID: gist.id, ownerID: try ownerID, filename: draft.filename)
            if sourceEqual(found.content, sent) {
                try updateCache(draft.accountID) {
                    $0.insert(found.gist)
                    $0.store(sent, of: draft.filename, in: found.gist)
                }
                return try await draftStore.confirm(
                    draft, gistID: found.gist.id,
                    base: GitHubVersion(text: sent, revision: found.gist.revision))
            }
        }
        return try await draftStore.forgetSent(draft)
    }

    /// A new day joins the Daily notes gist GitHub has, which the web may have started since this
    /// iPhone last saw the list, and creates one only when there's none. The gist joins the cached
    /// list, so the day finds it before the next refresh even if this publish doesn't land.
    private func joinDailyGist(_ draft: GistFileDraft, on github: GitHubClient) async throws -> GistFileDraft {
        guard let daily = try await github.listGists().first(where: \.isDailyNote) else { return draft }
        try updateCache(draft.accountID) { $0.insert(daily) }
        return try await draftStore.join(draft, gistID: daily.id)
    }
}

extension GistFileEditor {
    public enum PublishReason: Equatable, Sendable {
        case manual
        case autosave
        case background
    }

    var isPublishing: Bool { publishing != nil }

    struct AutosaveRequest: Equatable {
        let generation: UInt64
        let eligible: Bool
    }

    var autosaveRequest: AutosaveRequest {
        AutosaveRequest(
            generation: editor.generation,
            eligible: autosaveAllowed && status == .unpublished && hasUnpublishedChanges)
    }

    private var autosaveAllowed: Bool {
        model.isForeground && model.account?.id == file.accountID
            && model.phase == .ready && model.refreshFailure == nil
            && model.account?.preferences.booleanValue(.isAutoSaveEnabled) == true
            && canEdit && !file.isDeletedOnGitHub
    }

    private func publicationAllowed(reason: PublishReason) -> Bool {
        // A note you deleted stays off GitHub while the delete waits its turn.
        guard !model.isDeleting(file) else { return false }
        return switch reason {
        case .manual: true
        case .autosave: autosaveAllowed
        case .background:
            model.account?.id == file.accountID && editor.isSettled
        }
    }

    /// Schedules autosave now and again whenever its request changes, such as with each keystroke.
    func observeAutosave() {
        let requests = Observations<AutosaveRequest, Never>.untilFinished { [weak self] in
            guard let self else { return .finish }
            return .next(autosaveRequest)
        }
        Task { [weak self] in
            for await _ in requests { self?.updateAutosave() }
        }
    }

    @discardableResult
    func updateAutosave() -> Task<Void, Never>? {
        let request = autosaveRequest
        guard request != scheduledAutosave else { return autosaveTask }
        scheduledAutosave = request
        autosaveTask?.cancel()
        autosaveTask = nil
        guard request.eligible else { return nil }
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, autosaveRequest == request else { return }
            autosaveTask = nil
            await publish(reason: .autosave)
        }
        return autosaveTask
    }

    /// Points the file at the gist its publish just cached, so a new note's first publish gives it one.
    private func adoptPublishedGist() {
        guard file.draft?.conflict == nil,
            let gist = model.gistCache?.gists.first(where: { $0.id == file.gistID })
        else { return }
        file.gist = gist
    }

    func waitForPublication() async {
        await publishing?.value
    }

    /// Leaving a note publishes your edits.
    public func leave() async {
        editor.commitComposition()
        guard await waitForLocalSave() else { return }
        if !hasUnpublishedChanges, file.gistID == nil { return model.close(self) }
        guard hasUnpublishedChanges else { return }
        await publish(reason: .background)
    }

    public func publish(
        reason: PublishReason = .manual,
        shouldContinue: @escaping @MainActor @Sendable () -> Bool = { true }
    ) async {
        guard !Task.isCancelled, shouldContinue() else { return }
        if reason == .background { await waitForPublication() }
        guard !Task.isCancelled, shouldContinue(), publicationAllowed(reason: reason) else { return }
        // Publishing again, as after reconnecting, retries whatever stopped the last publish.
        if reason == .manual { failure = nil }
        if reason != .manual, !hasUnpublishedChanges { return }
        guard canEdit, status.canPublish else { return }
        autosaveTask?.cancel()
        autosaveTask = nil
        let task = Task {
            await send(reason: reason, shouldContinue: shouldContinue)
            publishing = nil
        }
        publishing = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func send(
        reason: PublishReason, shouldContinue: @escaping @MainActor @Sendable () -> Bool
    ) async {
        guard await waitForLocalSave(), !Task.isCancelled, shouldContinue(), canEdit,
            publicationAllowed(reason: reason)
        else { return }
        failure = nil
        do {
            var draft = file.nextDraft
            // A new gist or a new day publishes when you ask, even before you type in it.
            if reason == .manual, !hasStoredDraft, draft.gistID == nil {
                draft = try await model.keep(draft)
            }
            if let result = try await model.publish(draft) { await adopt(result) }
            adoptPublishedGist()
        } catch {
            if !(error is CancellationError || (error as? URLError)?.code == .cancelled) {
                logger.error(
                    "Publishing failed: \(String(reflecting: type(of: error)), privacy: .public)")
                failure = Failure(error)
            }
            // The publish may have recorded sent text or found its gist before it stopped.
            if let stored = try? await model.current(file.nextDraft) { file.update(stored) }
        }
    }
}
