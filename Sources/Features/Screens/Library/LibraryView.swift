#if os(iOS)
import Store
import SwiftUI

extension View {
    public func libraryRail(
        isVisible: Bool, today: DailyNote,
        create: @escaping @MainActor () -> Void, openToday: @escaping @MainActor () -> Void
    ) -> some View {
        toolbar {
            if isVisible {
                ToolbarItemGroup(placement: .primaryAction) {
                    LibraryView.newGistButton(action: create)
                    TodayButton(summary: today, action: openToday)
                }
            }
        }
    }

    func deletionConfirmation(
        title: String, isDailyNote: Bool, isPresented: Binding<Bool>, delete: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            String(localized: "Delete “\(title)”?", bundle: .module),
            isPresented: isPresented, titleVisibility: .visible
        ) {
            Button(String(localized: "Delete", bundle: .module), role: .destructive, action: delete)
        } message: {
            if isDailyNote {
                Text(
                    "This deletes the daily note from this iPhone and GitHub, including changes that haven’t been published. This can’t be undone.",
                    bundle: .module)
            } else {
                Text(
                    "This deletes the gist from this iPhone and GitHub, including changes that haven’t been published. This can’t be undone.",
                    bundle: .module)
            }
        }
    }
}

public struct LibraryActions {
    public var refresh: () async -> Void = {}
    public var create: @MainActor () -> Void = {}
    public var today: @MainActor () -> Void = {}
    public var select: (String) -> Void = { _ in }
    public var reconnect: () -> Void = {}
    public var recoverStatus: @MainActor () -> Void = {}
    public var settings: () -> Void = {}
    public var togglePin: (String) -> Void = { _ in }
    public var toggleArchive: (String) -> Void = { _ in }
    public var openComments: (String) -> Void = { _ in }
    public var delete: (String) -> Void = { _ in }

    public init() {}
}

public struct LibraryView: View {
    @Bindable private var state: LibraryState
    private let actions: LibraryActions
    private let isSidebar: Bool
    private let isSignedOut: Bool
    private let isLoading: Bool
    private let failure: Failure?
    @Binding private var expandedSections: Set<LibrarySection>
    @Binding private var isPinnedExpanded: Bool
    @State private var collapsedDateGroups: Set<DateGroup> = []
    @State private var pendingDeletion: String?
    @State private var swipedRows: Set<String> = []
    @State private var afterSwipe: [String: () -> Void] = [:]
    @State private var showingTags = false
    @State private var tagQuery = ""
    @State private var isSearchPresented = false
    @ScaledMetric(relativeTo: .body) private var compactRowInset: CGFloat = 16
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `isSidebar` comes from the split view's owner, because a sidebar column always reads as compact.
    public init(
        state: LibraryState, actions: LibraryActions, isSidebar: Bool,
        isSignedOut: Bool = false, isLoading: Bool = false, failure: Failure? = nil,
        expandedSections: Binding<Set<LibrarySection>>, isPinnedExpanded: Binding<Bool>
    ) {
        self.state = state
        self.actions = actions
        self.isSidebar = isSidebar
        self.isSignedOut = isSignedOut
        self.isLoading = isLoading
        self.failure = failure
        _expandedSections = expandedSections
        _isPinnedExpanded = isPinnedExpanded
    }

    public var body: some View {
        navigationList
            .navigationTitle(isSignedOut ? "" : String(localized: "GistPad", bundle: .module))
            .navigationSubtitle(isSignedOut ? "" : state.count(in: .gists).map(LibraryState.gistCountLabel) ?? "")
            .toolbarTitleDisplayMode(.inline)
            .navigationSplitViewColumnWidth(min: 240, ideal: 320, max: 400)
            .refreshable { await actions.refresh() }
            .toolbar { libraryToolbar }
            .sheet(isPresented: $showingTags) { tagFilters }
            .scrollEdgeEffectStyle(.soft, for: .all)
    }

    @ViewBuilder
    private var navigationList: some View {
        if isSignedOut {
            signedOutInvitation
        } else {
            // Search belongs to the Library column with one placement, so folding and rotating
            // never move it into the detail.
            // Platform gap: UIKit places a minimized search button past an overlay sidebar's
            // trailing edge. Remove the sidebar's .automatic when the button lands inside.
            styledList
                .searchable(text: $state.query, isPresented: $isSearchPresented, placement: .toolbar)
                .searchToolbarBehavior(isSidebar ? .automatic : .minimize)
        }
    }

    @ViewBuilder
    private var styledList: some View {
        if isSidebar {
            libraryList.listStyle(.sidebar)
        } else {
            libraryList.listStyle(.insetGrouped)
        }
    }

    private var libraryList: some View {
        List(selection: selection) {
            if !state.selectedTagIDs.isEmpty {
                searchScope
            }
            if !pinnedGists.isEmpty {
                pinnedSection
            }
            ForEach(state.dateSections(calendar: calendar), id: \.group) {
                dateSection($0.group, gists: $0.gists)
            }
            ForEach(displayedSections) { librarySection($0) }
            if !isLoading && (state.hasFilters ? !state.hasMatches : !hasVisibleGists) {
                emptyState
            }
        }
        .headerProminence(.increased)
        .scrollDismissesKeyboard(.immediately)
        .environment(\.defaultMinListRowHeight, 44)
        .accessibilityIdentifier("library-list")
        .animation(reduceMotion ? nil : .default, value: listedRows)
    }

    /// Each section's rows, so a row animates when it arrives, leaves or changes section, such
    /// as on a pin, but not while you type in it.
    private var listedRows: [[String]] {
        [pinnedGists.map(\.id)]
            + state.dateSections(calendar: calendar).map { $0.gists.map(\.id) }
            + displayedSections.map { state.matchingGists(in: $0).map(\.id) }
    }

    /// The sidebar highlights the open gist. Compact lists push it instead, and losing a
    /// visible row is not leaving the open gist.
    private var selection: Binding<String?> {
        Binding(
            get: { isSidebar ? state.selectedID : nil },
            set: { if let id = $0 { actions.select(id) } })
    }

    private var pinnedGists: [GistItem] {
        state.matchingGists(in: .gists).filter(\.isPinned)
    }

    private var pinnedSection: some View {
        disclosureSection(isExpanded: $isPinnedExpanded) {
            rows(pinnedGists)
        } header: {
            sectionHeader(
                Text("Pinned", bundle: .module), symbol: "pin", count: pinnedGists.count,
                countLabel: LibraryState.gistCountLabel(pinnedGists.count),
                isExpanded: $isPinnedExpanded, id: "library-section-pinned")
        }
    }

    /// Search results are plain sections, like Notes. Otherwise sections collapse.
    @ViewBuilder
    private func disclosureSection<Rows: View, Header: View>(
        isExpanded: Binding<Bool>, @ViewBuilder rows: () -> Rows, @ViewBuilder header: () -> Header
    ) -> some View {
        if state.hasFilters {
            Section { rows() } header: { header() }
        } else {
            Section(isExpanded: isExpanded) { rows() } header: { header() }
        }
    }

    // Platform gap: Section(isExpanded:) draws a disclosure only in the sidebar style. Remove the
    // compact header button when .insetGrouped draws one too.
    /// In compact width the whole header is one disclosure button ending in Notes' circled
    /// chevron. The sidebar draws and handles its own.
    @ViewBuilder
    private func sectionHeader(
        _ title: Text, symbol: String? = nil, count: Int?, countLabel: String?,
        isExpanded: Binding<Bool>, id: String
    ) -> some View {
        let isCollapsible = !state.hasFilters
        // At accessibility sizes the sidebar header keeps only its title, so it wraps between
        // words. VoiceOver still reads the count from the header's value.
        let titleOnly = isSidebar && dynamicTypeSize.isAccessibilitySize
        let label = HStack(alignment: .firstTextBaseline) {
            if let symbol, !titleOnly {
                Label { title } icon: { Image(systemName: symbol) }
            } else {
                title
            }
            Spacer(minLength: 8)
            if let count, !titleOnly {
                let number = Text(count, format: .number).monospacedDigit()
                // The sidebar already draws its headers in secondary ink, so the count shares it.
                (isSidebar ? number : number.foregroundStyle(.secondary))
                    .fixedSize()
            }
            if !isSidebar && isCollapsible {
                // UIKit's secondary label, which is what Notes' disc uses (SwiftUI's
                // hierarchical `.secondary` renders a flatter, different gray).
                Image(
                    systemName: isExpanded.wrappedValue
                        ? "chevron.down.circle.fill" : "chevron.forward.circle.fill"
                )
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .contentTransition(.symbolEffect(.replace))
            }
        }
        let expansion = !isCollapsible ? nil : isExpanded.wrappedValue
            ? String(localized: "Expanded", bundle: .module)
            : String(localized: "Collapsed", bundle: .module)
        let value = [countLabel, expansion].compactMap { $0 }.joined(separator: ", ")
        Group {
            if isSidebar || !isCollapsible {
                label
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : .default) {
                        isExpanded.wrappedValue.toggle()
                    }
                } label: {
                    // A plain button only hits its ink, and Notes toggles from anywhere on the header.
                    label.contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: value))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(id)
    }

    /// With nothing to list, the empty state explains a failure instead of the toolbar.
    private var explainsFailure: Bool { !isLoading && !state.hasFilters && !hasVisibleGists }

    private var hasVisibleGists: Bool {
        !state.matchingGists(in: .gists).isEmpty || !displayedSections.isEmpty
    }

    private var displayedSections: [LibrarySection] {
        state.secondarySections.filter {
            !state.hasFilters || !state.matchingGists(in: $0).isEmpty
        }
    }

    private func isExpanded(_ section: LibrarySection) -> Binding<Bool> {
        Binding(
            get: { expandedSections.contains(section) },
            set: { if $0 { expandedSections.insert(section) } else { expandedSections.remove(section) } })
    }

    private func isExpanded(_ group: DateGroup) -> Binding<Bool> {
        Binding(
            get: { !collapsedDateGroups.contains(group) },
            set: { if $0 { collapsedDateGroups.remove(group) } else { collapsedDateGroups.insert(group) } })
    }

    private func librarySection(_ section: LibrarySection) -> some View {
        let count = state.count(in: section)
        return disclosureSection(isExpanded: isExpanded(section)) {
            rows(state.matchingGists(in: section), section: section)
        } header: {
            sectionHeader(
                Text(verbatim: section.title), symbol: section.symbol, count: count,
                countLabel: count.map {
                    section == .dailyNotes
                        ? LibraryState.dailyNoteCountLabel($0) : LibraryState.gistCountLabel($0)
                },
                isExpanded: isExpanded(section),
                id: "library-collection-\(section.rawValue)")
        }
    }

    @ViewBuilder
    private func dateSection(_ group: DateGroup, gists: [GistItem]) -> some View {
        if group == .undated {
            Section {
                rows(gists)
            }
        } else {
            let title = group.title(locale: locale, calendar: calendar)
            disclosureSection(isExpanded: isExpanded(group)) {
                rows(gists)
            } header: {
                sectionHeader(
                    Text(verbatim: title), count: gists.count,
                    countLabel: LibraryState.gistCountLabel(gists.count),
                    isExpanded: isExpanded(group), id: "library-section-\(title)")
            }
        }
    }

    private var searchScope: some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                TagLabels(
                    tags: state.tags.filter { state.selectedTagIDs.contains($0.id) },
                    isSelected: true
                )
                if let count = state.resultGistCount {
                    Text(verbatim: LibraryState.gistCountLabel(count))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .accessibilityIdentifier("library-filter-count")
                }
                Button(String(localized: "Clear Tag Filter", bundle: .module), systemImage: "xmark.circle.fill") {
                    state.selectedTagIDs = []
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("library-filter-clear")
            }
            .padding(.vertical, 4)
        }
    }

    fileprivate static func newGistButton(action: @escaping @MainActor () -> Void) -> some View {
        Button(String(localized: "New Gist", bundle: .module), systemImage: "square.and.pencil", action: action)
            .accessibilityIdentifier("library-create")
    }

    private var artwork: some View {
        Image("Artwork", bundle: .module)
            .resizable()
            .scaledToFit()
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
    }

    private var signedOutInvitation: some View {
        ContentUnavailableView {
            artwork
            Text("Welcome to GistPad", bundle: .module)
                .font(.title2.weight(.semibold))
        } description: {
            Text("Your knowledge and daily notes, kept in GitHub gists.", bundle: .module)
        } actions: {
            Button(String(localized: "Sign in with GitHub", bundle: .module), action: actions.reconnect)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("library-sign-in")
        }
    }

    /// With no gists to show, the empty state is also where a failed first load explains itself.
    private var emptyState: some View {
        Section {
            switch failure {
            case _ where state.hasFilters:
                ContentUnavailableView.search(text: state.query)
            case let failure?:
                ContentUnavailableView {
                    Label(String(localized: "Couldn’t Load Your Gists", bundle: .module), systemImage: "exclamationmark.circle")
                } description: {
                    Text(verbatim: failure.message)
                } actions: {
                    if let action = failure.action {
                        Button(action.title, action: actions.recoverStatus)
                    }
                }
            case nil:
                ContentUnavailableView {
                    artwork
                    Text("No Gists Yet", bundle: .module)
                        .font(.title2.weight(.semibold))
                } description: {
                    Text("A thought, a list, a little thing worth keeping. Start your first gist.", bundle: .module)
                } actions: {
                    Button(String(localized: "New Gist", bundle: .module), action: actions.create)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .listRowBackground(Color.clear)
    }

    /// Gives Edit its red minus, which reveals the row's own Delete.
    private func rows(_ gists: [GistItem], section: LibrarySection = .gists) -> some View {
        ForEach(gists) { gistRow($0, section: section) }
            .onDelete { $0.forEach { actions.delete(gists[$0].id) } }
    }

    private func gistRow(
        _ gist: GistItem, section: LibrarySection
    ) -> some View {
        NavigationLink(value: gist.id) {
            GistRow(
                gist: gist, tags: state.tags(for: gist), today: state.day,
                showsStar: section != .starred)
        }
        .accessibilityIdentifier("library-note-\(gist.id)")
        .navigationLinkIndicatorVisibility(.hidden)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        // The row's own padding is its whole vertical rhythm, so the List adds none.
        .listRowInsets(.vertical, 0)
        // Compact rows sit 16 pt inside the card. The sidebar keeps the system inset.
        .listRowInsets(.horizontal, isSidebar ? nil : compactRowInset)
        .contextMenu { rowActions(gist) }
        .accessibilityActions {
            if gist.supportsComments {
                Button(String(localized: "Open Comments", bundle: .module)) { actions.openComments(gist.id) }
            }
        }
        .deletionConfirmation(
            title: gist.displayTitle(now: state.day, locale: locale, calendar: calendar),
            isDailyNote: gist.isDailyNote,
            isPresented: Binding(
                get: { pendingDeletion == gist.id },
                set: { if !$0 { pendingDeletion = nil } }),
            delete: { actions.delete(gist.id) })
        // Revealing Delete is its confirmation, so it deletes with no dialog.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if gist.isOwned {
                Button(String(localized: "Delete", bundle: .module), systemImage: "trash", role: .destructive) {
                    swipedRows.remove(gist.id)
                    actions.delete(gist.id)
                }
                .labelStyle(.iconOnly)
            }
            if gist.canPinAndArchive {
                Button(archived: gist.isArchived) {
                    performAfterSwipe(gist.id) { actions.toggleArchive(gist.id) }
                }
                .labelStyle(.iconOnly)
            }
        } onPresentationChanged: { swipePresentationChanged($0, for: gist.id) }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if gist.canPinAndArchive {
                Button(pinned: gist.isPinned) {
                    performAfterSwipe(gist.id) { actions.togglePin(gist.id) }
                }
                .labelStyle(.iconOnly)
            }
        } onPresentationChanged: { swipePresentationChanged($0, for: gist.id) }
        .deleteDisabled(!gist.isOwned)
    }

    // Platform gap: List freezes a swiped cell in place if it moves to another section while its
    // swipe is still resetting. Remove this deferral, swipedRows and afterSwipe when a swipe
    // action can move its row cleanly without waiting for onPresentationChanged(false). Actions
    // triggered without an open swipe, such as from VoiceOver, run at once.
    private func performAfterSwipe(_ rowID: String, _ action: @escaping () -> Void) {
        if swipedRows.contains(rowID) {
            afterSwipe[rowID] = action
        } else {
            action()
        }
    }

    private func swipePresentationChanged(_ isPresented: Bool, for rowID: String) {
        if isPresented {
            swipedRows.insert(rowID)
        } else {
            swipedRows.remove(rowID)
            afterSwipe.removeValue(forKey: rowID)?()
        }
    }

    @ViewBuilder
    private func rowActions(_ gist: GistItem) -> some View {
        if gist.supportsComments {
            Button(
                String(localized: "Open Comments", bundle: .module), systemImage: "text.bubble"
            ) { actions.openComments(gist.id) }
        }
        if gist.canPinAndArchive {
            Button(pinned: gist.isPinned) { actions.togglePin(gist.id) }
            Button(archived: gist.isArchived) { actions.toggleArchive(gist.id) }
        }
        if gist.isOwned {
            Divider()
            Button(
                String(localized: "Delete", bundle: .module), systemImage: "trash",
                role: .destructive
            ) { pendingDeletion = gist.id }
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        if !isSignedOut {
            ToolbarItem(placement: .topBarLeading) { EditButton().disabled(!hasVisibleGists) }
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            if !isSearchPresented {
                if let failure, !explainsFailure {
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        GitHubStatusControl(failure: failure, recover: actions.recoverStatus)
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    tagFilterButton
                }
            }
            if !isSidebar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Self.newGistButton(action: actions.create)
                    TodayButton(summary: state.today, action: actions.today)
                    settingsButton
                }
            }
        }
        if isSidebar || isSignedOut {
            ToolbarItem(placement: .primaryAction) {
                settingsButton
            }
        }
    }

    private var settingsButton: some View {
        Button(String(localized: "Settings", bundle: .module), systemImage: "gearshape", action: actions.settings)
            .accessibilityIdentifier("library-settings")
    }

    private var tagFilterButton: some View {
        Button(String(localized: "Filter by Tags", bundle: .module), systemImage: "tag") {
            showingTags = true
        }
        // The system blue that confirm buttons use, not the personal accent.
        .tint(state.selectedTagIDs.isEmpty ? .primary : Color(uiColor: .tintColor))
        .disabled(state.tags.isEmpty)
        .accessibilityValue(Text("\(state.selectedTagIDs.count) selected", bundle: .module))
        .accessibilityIdentifier("library-filter-tags")
    }

    private var tagFilters: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(state.tags.matching(tagQuery)) { tag in
                        let count = state.gistCount(tagged: tag.id)
                        TagChoice(tag: tag, isSelected: state.selectedTagIDs.contains(tag.id), count: count) {
                            state.selectedTagIDs.formSymmetricDifference([tag.id])
                        }
                        .accessibilityValue(Text(verbatim: LibraryState.gistCountLabel(count)))
                        .accessibilityIdentifier("library-tag-filter-\(tag.id)")
                    }
                }
                if !state.selectedTagIDs.isEmpty {
                    Button(String(localized: "Clear Tag Filter", bundle: .module)) {
                        state.selectedTagIDs = []
                    }
                }
            }
            .navigationTitle(Text("Filter by Tags", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $tagQuery, prompt: Text("Search tags", bundle: .module))
            .overlay {
                if state.tags.matching(tagQuery).isEmpty {
                    ContentUnavailableView.search(text: tagQuery)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { showingTags = false }
                        .accessibilityIdentifier("library-tag-filter-close")
                }
            }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
#endif
