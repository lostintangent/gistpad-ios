import Foundation
import Model
import Screens
import Store

extension GistActions {
    /// The open file's verbs, run by the model. The root view passes how to present a sheet or
    /// Intelligence, and anything that opens over the file closes Comments first.
    init(
        _ fileEditor: GistFileEditor, model: GistPadModel, comments: CommentsState,
        undoManager: UndoManager?, present: @escaping (RootView.Sheet) -> Void,
        intelligence: @escaping () -> Void
    ) {
        var actions = GistActions()
        if CommentsState.supports(fileEditor.file) {
            actions.comments = {
                if comments.isPresented {
                    comments.hide()
                } else {
                    comments.open(for: fileEditor)
                }
            }
        }
        actions.reviewChanges = {
            guard let review = fileEditor.file.draft, review.conflict != nil else { return }
            present(.review(.init(fileEditor: fileEditor, review: review)))
        }
        actions.reconnect = { Task { await model.signIn() } }
        // Read at the tap, so an alert names the file as its row does, even after a rename.
        let name = { fileEditor.details.displayTitle(now: .now, locale: .current, calendar: .current) }
        let rename = { (kind: RenameSheet.Kind) in
            present(.rename(
                RenameTarget(draft: fileEditor.file.nextDraft, title: fileEditor.details.title, kind: kind)))
        }
        // A daily note is a file, not a gist. It shares and deletes, but nothing pins, stars,
        // archives, tags or renames the gist around it, and the Library picks the other days.
        let isGist = !fileEditor.details.isDailyNote
        if isGist, let gistID = fileEditor.file.gist?.id {
            actions.selectFile = { filename in
                Task { await model.open(.gist(id: gistID, filename: filename)) }
            }
            actions.tags = { present(.tags(TagTarget(fileEditor, gistID: gistID, model: model))) }
            if !fileEditor.file.isDeletedOnGitHub {
                actions.togglePin = {
                    let pinned = !fileEditor.details.isPinned
                    let title = pinned
                        ? String(localized: "Couldn’t Pin “\(name())”")
                        : String(localized: "Couldn’t Unpin “\(name())”")
                    model.perform(.preferences([.setPinned(gistID: gistID, pinned: pinned)]), titled: title)
                }
                actions.toggleStar = {
                    let starred = !fileEditor.details.isStarred
                    let title = starred
                        ? String(localized: "Couldn’t Star “\(name())”")
                        : String(localized: "Couldn’t Unstar “\(name())”")
                    model.perform(.star(gistID: gistID, starred), titled: title)
                }
                if fileEditor.details.isOwned {
                    actions.toggleArchive = {
                        model.setArchived(
                            !fileEditor.details.isArchived, gistID: gistID, name: name(),
                            undoManager: undoManager)
                    }
                    actions.addFile = { rename(.addFile) }
                    // A file's new name must end in .md, so a page keeps its own.
                    if !fileEditor.file.isHTML {
                        actions.renameFile = { rename(.filename) }
                    }
                }
            }
        }
        if isGist, fileEditor.details.isOwned, !fileEditor.file.isDeletedOnGitHub {
            actions.rename = { rename(.title) }
        }
        if fileEditor.deletion != nil {
            actions.delete = {
                // Read at confirmation, so a file that published meanwhile deletes from GitHub.
                guard let deletion = fileEditor.deletion else { return }
                model.perform(.delete(deletion), titled: String(localized: "Couldn’t Delete “\(name())”"))
            }
        }
        actions.find = {
            fileEditor.mode = .edit
            fileEditor.editor.find(replacing: true)
        }
        let afterCommentsClose = { (action: @escaping () -> Void) in
            { comments.performAfterClosing(action) }
        }
        // Intelligence reads and edits Markdown, so a page doesn't offer it.
        if !fileEditor.file.isHTML {
            actions.intelligence = afterCommentsClose(intelligence)
        }
        actions.tags = actions.tags.map(afterCommentsClose)
        actions.rename = actions.rename.map(afterCommentsClose)
        actions.renameFile = actions.renameFile.map(afterCommentsClose)
        actions.addFile = actions.addFile.map(afterCommentsClose)
        actions.find = afterCommentsClose(actions.find)
        actions.reviewChanges = afterCommentsClose(actions.reviewChanges)
        actions.delete = actions.delete.map(afterCommentsClose)
        self = actions
    }
}

extension GistActions {
    /// A gist on its way has its Comments button from the start, which opens them once it arrives.
    init(opening: Opening?, comments: CommentsState) {
        self.init()
        guard let opening, opening.isPublished, !opening.details.isDailyNote else { return }
        self.comments = { comments.requestedRowID = opening.rowID }
    }
}

struct RenameTarget: Identifiable {
    let id = UUID()
    let draft: GistFileDraft
    let title: String
    let kind: RenameSheet.Kind
}

extension RenameSheet {
    /// Saves the new title or filename, or adds the file, through the model.
    init(_ target: RenameTarget, model: GistPadModel) {
        let initialValue = switch target.kind {
        case .title: target.title
        case .filename: target.draft.filename
        case .addFile: ""
        }
        self.init(kind: target.kind, initialValue: initialValue) { value in
            let draft = target.draft
            switch target.kind {
            case .title:
                if let gistID = draft.gistID {
                    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ChangeError.invalidTitle
                    }
                    model.perform(
                        .rename(gistID: gistID, to: value),
                        titled: String(localized: "Couldn’t Rename “\(target.title)”"))
                } else {
                    try await model.rename(draft, to: value)
                }
            case .filename:
                try await model.renameFile(draft, to: value)
            case .addFile:
                guard let gistID = draft.gistID else { throw ChangeError.publicationInProgress }
                try await model.addFile(named: value, to: gistID)
            }
        }
    }
}
