#if DEBUG
    import Foundation
    import Screens
    import Model
    import Platform
    import Store

    /// The one launch contract for UI tests and captures. `--fixture standard|empty|signed-out|offline|unreachable|showcase` runs the
    /// real app against the fixture GitHub. `--open <gist>[/<file>]` (or `today`), `--mode edit|preview|split`,
    /// `--query <text>`, `--sheet tags|settings|today|intelligence|comments` and `--accent <#RRGGBB>` start it
    /// where a test or capture needs it.
    struct FixtureLaunch {
        enum Fixture: String { case standard, empty, signedOut = "signed-out", offline, unreachable, showcase }
        enum Sheet: String { case tags, settings, today, intelligence, comments }

        let fixture: Fixture
        let link: GistPadLink?
        let mode: FileMode?
        let query: String?
        let sheet: Sheet?
        let accent: String?

        static let current = FixtureLaunch(arguments: ProcessInfo.processInfo.arguments)

        init?(arguments: [String]) {
            func value(_ flag: String) -> String? {
                arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
            }
            guard let fixture = value("--fixture") else { return nil }
            self.fixture = Fixture(rawValue: fixture)!
            link = value("--open").map {
                GistPadLink(url: URL(string: $0 == "today" ? "gistpad://today" : "gistpad://note/\($0)")!)!
            }
            mode = value("--mode").map { ["edit": FileMode.edit, "preview": .preview, "split": .split][$0]! }
            query = value("--query")
            sheet = value("--sheet").map { Sheet(rawValue: $0)! }
            accent = value("--accent")
        }

        /// Settings that would otherwise carry over from the last launch.
        static let defaults: UserDefaults = {
            let defaults = UserDefaults(suiteName: "dev.gistpad.fixture")!
            defaults.removePersistentDomain(forName: "dev.gistpad.fixture")
            return defaults
        }()

        /// The sheet still to present. The root view clears it once it's up. Today arrives as a link.
        static var pendingSheet = current?.sheet == .today ? nil : current?.sheet

        /// The mode still to apply to `--open`. The root view clears it once that file activates,
        /// so `--open launch --mode edit` or `split` overrides a page's default of Preview.
        static var pendingMode = current?.link == nil ? nil : current?.mode

        func model() async throws -> GistPadModel {
            let server = FixtureServer()
            if fixture == .standard || fixture == .offline { FixtureLibrary.seed(server) }
            if fixture == .showcase { FixtureLibrary.seedShowcase(server) }
            let accounts = server.accounts()
            if fixture != .signedOut {
                let account = try await accounts.signIn()
                let seeded =
                    switch fixture {
                    case .empty: [GistPadPreferences.Change]()
                    case .showcase: FixtureLibrary.showcasePreferences
                    default: FixtureLibrary.preferences
                    }
                _ = try await accounts.update(seeded + (accent.map { [.setAccentColor($0)] } ?? []), accountID: account.id)
            }
            let store = try GistFileDraftStore.open(inMemory: true)
            if fixture == .offline, let account = try await accounts.connectedAccount() {
                let github = accounts.githubClient(accountID: account.id)
                try await GistCache(
                    accountID: account.id, owned: github.listGists(), starred: github.listStarredGists()
                ).save(to: store.modelContainer)
            }
            if fixture == .offline || fixture == .unreachable {
                server.intercept { _ in throw URLError(.notConnectedToInternet) }
            }
            if let link = sheet == .today ? .addToToday : link { PendingLink.shared.link = link }
            let model = GistPadActions.connect(
                GistPadModel(accounts: accounts, drafts: store, defaults: Self.defaults))
            if let query { model.state.query = query }
            return model
        }

        func layout() -> LayoutPreferences {
            let layout = LayoutPreferences(defaults: Self.defaults)
            if let mode { layout.select(mode) }
            return layout
        }
    }
#endif
