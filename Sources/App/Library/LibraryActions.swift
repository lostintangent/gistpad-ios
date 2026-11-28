import Foundation
import Model
import Screens
import Store

extension LibraryActions {
    /// The Library's verbs, run by the model. The root view passes the ones that move navigation:
    /// opening a row or its comments, opening Today and showing Settings.
    init(
        model: GistPadModel, undoManager: UndoManager?,
        select: @escaping (String) -> Void, openComments: @escaping (String) -> Void,
        today: @escaping @MainActor () -> Void, settings: @escaping () -> Void
    ) {
        var actions = LibraryActions()
        actions.refresh = { await model.refresh() }
        actions.create = { Task { await model.open(.new) } }
        actions.today = today
        actions.select = select
        actions.openComments = openComments
        actions.settings = settings
        actions.reconnect = { Task { await model.signIn() } }
        actions.recoverStatus = {
            Task {
                if model.refreshFailure?.action == .reconnect {
                    await model.signIn()
                } else {
                    await model.refresh()
                }
            }
        }
        let row = { (id: String) in model.state.gists.first { $0.id == id } }
        // An alert names the row as the Library shows it.
        let name = { (row: GistItem?) in
            row?.displayTitle(now: .now, locale: .current, calendar: .current) ?? ""
        }
        actions.togglePin = { rowID in
            let item = row(rowID)
            guard let item, let id = item.gistID else {
                model.failure = Failure(
                    String(localized: "You can pin this gist after it publishes."),
                    title: String(localized: "Couldn’t Pin “\(name(item))”"))
                return
            }
            let title = item.isPinned
                ? String(localized: "Couldn’t Unpin “\(name(item))”")
                : String(localized: "Couldn’t Pin “\(name(item))”")
            model.run(titled: title) {
                try await model.updatePreferences([.setPinned(gistID: id, pinned: !item.isPinned)])
            }
        }
        actions.toggleArchive = { rowID in
            let item = row(rowID)
            guard let item, let id = item.gistID else {
                model.failure = Failure(
                    String(localized: "You can archive this gist after it publishes."),
                    title: String(localized: "Couldn’t Archive “\(name(item))”"))
                return
            }
            model.setArchived(!item.isArchived, gistID: id, name: name(item), undoManager: undoManager)
        }
        actions.delete = { rowID in
            guard let deletion = model.deletion(forRow: rowID) else { return }
            model.run(titled: String(localized: "Couldn’t Delete “\(name(row(rowID)))”")) {
                try await model.delete(deletion)
            }
        }
        self = actions
    }
}
