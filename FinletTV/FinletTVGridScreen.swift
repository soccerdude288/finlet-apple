import SwiftUI

// MARK: - Sort / filter (TV copy of FinletGridArrangement — FinletGridContent is excluded)

enum FinletTVGridSort: String, CaseIterable, Identifiable, Hashable {
    case serverOrder
    case releaseYear
    case recentlyAdded

    var id: String { rawValue }

    func title(for kind: GridKind) -> String {
        switch self {
        case .serverOrder:
            if case .playlist = kind { return "Playlist Order" }
            return "Name"
        case .releaseYear: return "Release Year"
        case .recentlyAdded: return "Recently Added"
        }
    }

    var symbol: String {
        switch self {
        case .serverOrder: return "textformat.abc"
        case .releaseYear: return "calendar"
        case .recentlyAdded: return "clock.arrow.circlepath"
        }
    }

    /// The two directions in words, natural direction first.
    func directionTitles(for kind: GridKind) -> (natural: String, reversed: String) {
        switch self {
        case .serverOrder:
            if case .playlist = kind { return ("Playlist Order", "Reversed") }
            return ("A to Z", "Z to A")
        case .releaseYear, .recentlyAdded:
            return ("Newest First", "Oldest First")
        }
    }
}

/// Movies / Shows narrowing. Home videos count as movies.
enum FinletTVGridTypeFilter: String, CaseIterable, Identifiable, Hashable {
    case all, movies, shows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Movies & Shows"
        case .movies: return "Movies"
        case .shows: return "Shows"
        }
    }

    func includes(_ item: MediaItem) -> Bool {
        switch self {
        case .all: return true
        case .movies: return item.type == .movie || item.type == .video
        case .shows: return item.type == .series
        }
    }
}

struct FinletTVGridArrangement: Equatable {
    var sort: FinletTVGridSort = .serverOrder
    /// Against the sort's natural direction: Z to A, or oldest first.
    var reversed = false
    var genre: String?
    var type: FinletTVGridTypeFilter = .all
    var unwatchedOnly = false

    var isFiltered: Bool { genre != nil || type != .all || unwatchedOnly }

    /// The A–Z rail only makes sense while the grid is in name order.
    func showsLetterIndex(for kind: GridKind) -> Bool {
        if case .playlist = kind { return false }
        return sort == .serverOrder
    }

    /// Runs after `visibleItems`, so it can only narrow what a profile sees.
    func apply(
        to items: [MediaItem],
        isPlayed: (MediaItem) -> Bool = { $0.userData?.played == true }
    ) -> [MediaItem] {
        var out = items
        if let genre {
            out = out.filter { ($0.genres ?? []).contains(genre) }
        }
        if type != .all {
            out = out.filter(type.includes)
        }
        if unwatchedOnly {
            out = out.filter { !isPlayed($0) }
        }
        let sorted: [MediaItem]
        switch sort {
        case .serverOrder:
            sorted = out
        case .releaseYear:
            sorted = Self.ordered(out, descendingBy: { $0.productionYear })
        case .recentlyAdded:
            sorted = Self.ordered(out, descendingBy: { $0.created })
        }
        return reversed ? Array(sorted.reversed()) : sorted
    }

    /// Words for what is active, shown under the title so the grid says how
    /// it is arranged without opening the menu.
    func summary(for kind: GridKind) -> [String] {
        let directions = sort.directionTitles(for: kind)
        let direction = reversed ? directions.reversed : directions.natural
        var parts: [String] = []
        if sort == .serverOrder {
            parts.append(direction)
        } else {
            parts.append("\(sort.title(for: kind)), \(direction)")
        }
        if type != .all { parts.append(type.title) }
        if unwatchedOnly { parts.append("Unwatched") }
        if let genre { parts.append(genre) }
        return parts
    }

    private static func ordered<Value: Comparable>(
        _ items: [MediaItem],
        descendingBy key: (MediaItem) -> Value?
    ) -> [MediaItem] {
        items.enumerated()
            .sorted { lhs, rhs in
                switch (key(lhs.element), key(rhs.element)) {
                case let (left?, right?):
                    return left == right ? lhs.offset < rhs.offset : left > right
                case (nil, .some):
                    return false
                case (.some, nil):
                    return true
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }
}

// MARK: - A–Z index

enum FinletTVGridLetterIndex {
    /// The filing letter, as the server's SortName files it: a leading
    /// "The", "A" or "An" skipped, accents folded, digits and symbols "#".
    static func letter(for name: String) -> String {
        var words = name.split(separator: " ").map(String.init)
        if words.count > 1, ["the", "a", "an"].contains(words[0].lowercased()) {
            words.removeFirst()
        }
        let first = words.joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .uppercased()
            .first { $0.isLetter || $0.isNumber }
        guard let first, first.isASCII, first.isLetter else { return "#" }
        return String(first)
    }

    /// Each letter present with the first item (in grid order) filed under
    /// it. The rail always reads alphabetically, "#" first, or Z to A when
    /// the grid runs that way, even if a server files a title differently
    /// from `letter(for:)` (the jump then lands on that letter's first
    /// title wherever it sits).
    static func entries(for items: [MediaItem]) -> [FinletTVLetterEntry] {
        var firstIDs: [String: String] = [:]
        var appearance: [String] = []
        for item in items {
            let letter = letter(for: item.name)
            if firstIDs[letter] == nil {
                firstIDs[letter] = item.id
                appearance.append(letter)
            }
        }
        let descending = (appearance.first ?? "") > (appearance.last ?? "")
        let ordered = appearance.sorted { lhs, rhs in
            // "#" files before A in both directions' reading order.
            if lhs == "#" { return !descending }
            if rhs == "#" { return descending }
            return descending ? lhs > rhs : lhs < rhs
        }
        return ordered.compactMap { letter in
            firstIDs[letter].map { FinletTVLetterEntry(letter: letter, itemID: $0) }
        }
    }
}

struct FinletTVLetterEntry: Equatable, Identifiable {
    var id: String { letter }
    let letter: String
    let itemID: String
}

// MARK: - Persistence (TV copy of FinletGridArrangementStore)

/// A grid's sort + filters, remembered per profile AND library so a kid
/// never inherits a grown-up's filter. Stores only the arrangement, never
/// items — it runs after `visibleItems`, so restoring it cannot widen what a
/// profile sees. A nil profile persists nothing.
struct FinletTVGridArrangementStore {
    var defaults: UserDefaults = .standard

    static func key(profileID: String, gridKey: String) -> String {
        "finlet.tv.grid.arrangement.\(profileID).\(gridKey)"
    }

    /// The newer fields are optional so arrangements saved before them
    /// still decode.
    private struct Stored: Codable {
        var sort: String
        var genre: String?
        var reversed: Bool?
        var type: String?
        var unwatchedOnly: Bool?
    }

    func load(profileID: String?, gridKey: String) -> FinletTVGridArrangement {
        guard let profileID,
              let data = defaults.data(forKey: Self.key(profileID: profileID, gridKey: gridKey)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let sort = FinletTVGridSort(rawValue: stored.sort)
        else { return FinletTVGridArrangement() }
        return FinletTVGridArrangement(
            sort: sort,
            reversed: stored.reversed ?? false,
            genre: stored.genre,
            type: stored.type.flatMap(FinletTVGridTypeFilter.init(rawValue:)) ?? .all,
            unwatchedOnly: stored.unwatchedOnly ?? false
        )
    }

    /// Saving the default removes the entry.
    func save(_ arrangement: FinletTVGridArrangement, profileID: String?, gridKey: String) {
        guard let profileID else { return }
        let key = Self.key(profileID: profileID, gridKey: gridKey)
        if arrangement == FinletTVGridArrangement() {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(Stored(
            sort: arrangement.sort.rawValue,
            genre: arrangement.genre,
            reversed: arrangement.reversed,
            type: arrangement.type.rawValue,
            unwatchedOnly: arrangement.unwatchedOnly
        )) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Grid screen

struct FinletTVGridState {
    private(set) var profileID: String?
    private(set) var items: [MediaItem] = []
    private(set) var phase: LoadState = .loading
    private(set) var refreshFailed = false
    private var requestID: UUID?

    mutating func activate(profileID: String?) {
        self.profileID = profileID
        items = []
        phase = .loading
        refreshFailed = false
        requestID = nil
    }

    mutating func begin(profileID: String?) -> UUID? {
        if self.profileID != profileID {
            activate(profileID: profileID)
        }
        guard profileID != nil else { return nil }
        let id = UUID()
        requestID = id
        if items.isEmpty { phase = .loading }
        refreshFailed = false
        return id
    }

    mutating func finish(
        _ result: Result<[MediaItem], QueryError>,
        visibleItems: [MediaItem],
        profileID: String,
        requestID: UUID,
        currentProfileID: String?
    ) {
        guard self.profileID == profileID,
              currentProfileID == profileID,
              self.requestID == requestID else { return }
        switch result {
        case .success(let fetched):
            items = fetched
            phase = LoadState(result: .success(visibleItems))
        case .failure:
            if items.isEmpty {
                phase = .failed
            } else {
                refreshFailed = true
                phase = .loaded
            }
        }
    }

    func items(for currentProfileID: String?) -> [MediaItem] {
        profileID == currentProfileID ? items : []
    }
}

struct FinletTVGridScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let title: String
    let kind: GridKindKey

    @State private var gridState = FinletTVGridState()
    @State private var arrangement = FinletTVGridArrangement()
    /// Storage key `arrangement` was last loaded for; saves only land while it
    /// matches the live profile + library, so a profile switch cannot write one
    /// profile's choice under another's key.
    @State private var arrangementKey: String?

    private var arrangementStorageKey: String { "\(store.profile?.id ?? "")|\(kind.gridKind.keyToken)" }

    private func restoreArrangement() {
        arrangement = FinletTVGridArrangementStore().load(
            profileID: store.profile?.id, gridKey: kind.gridKind.keyToken
        )
        arrangementKey = arrangementStorageKey
    }

    private func persistArrangement() {
        guard arrangementKey == arrangementStorageKey else { return }
        FinletTVGridArrangementStore().save(
            arrangement, profileID: store.profile?.id, gridKey: kind.gridKind.keyToken
        )
    }

    private var visible: [MediaItem] {
        store.visibleItems(gridState.items(for: store.profile?.id))
    }
    private var arranged: [MediaItem] { arrangement.apply(to: visible, isPlayed: store.isPlayed) }

    /// Offer Movies / Shows only when the grid holds both.
    private var offersTypeFilter: Bool {
        visible.contains { FinletTVGridTypeFilter.movies.includes($0) }
            && visible.contains { FinletTVGridTypeFilter.shows.includes($0) }
    }

    private var genreFacets: [String] {
        Array(Set(visible.flatMap { $0.genres ?? [] })).sorted()
    }

    var body: some View {
        content
            .navigationTitle(title)
            // The tvOS nav-bar title stayed pinned and drew over the posters
            // as they scrolled; the title lives in the grid's header
            // instead and scrolls away with it.
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { restoreArrangement() }
            .task(id: store.profile?.id) { await load() }
            .onChange(of: store.profile?.id) { _, profileID in
                if gridState.profileID != profileID {
                    gridState.activate(profileID: profileID)
                }
                restoreArrangement()
            }
            .onChange(of: arrangement) { _, _ in persistArrangement() }
            .refreshable { await load(policy: .reload) }
            .background(theme.bg.ignoresSafeArea())
    }

    @ViewBuilder private var content: some View {
        switch gridState.phase {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label(theme.copy.loadFailedTitle, systemImage: "wifi.exclamationmark")
            } description: {
                Text(theme.copy.loadFailedHint)
            } actions: {
                Button(theme.copy.tryAgain) { Task { await load() } }
                    .buttonStyle(.borderedProminent)
            }
        case .loaded, .empty:
            if visible.isEmpty {
                emptyState
            } else if arranged.isEmpty {
                ContentUnavailableView {
                    Label("No Matches", systemImage: "line.3.horizontal.decrease")
                } description: {
                    Text("Nothing in \(title) matches \(arrangement.summary(for: kind.gridKind).dropFirst().joined(separator: ", ")).")
                } actions: {
                    Button("Clear Filters") { arrangement = FinletTVGridArrangement() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                FinletTVPosterGrid(
                    items: arranged,
                    widthKind: .grid,
                    header: AnyView(header),
                    showsLetterIndex: arrangement.showsLetterIndex(for: kind.gridKind)
                )
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView(
            theme.copy.emptyGridTitle,
            systemImage: store.offline ? "wifi.slash" : "sparkles",
            description: Text(
                store.offline ? theme.copy.emptyGridOfflineHint : theme.copy.emptyGridHint
            )
        )
    }

    /// Title, Sort and Filter, and the refresh-failed notice: the first rows
    /// of the scroll content, so none of it floats over the art.
    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                arrangeMenu
            }
            arrangementSummary
            if gridState.refreshFailed { refreshFailedBar }
        }
    }

    /// The active sort and filters as quiet capsules under the title, so
    /// the grid always says how it is arranged. Not focusable.
    private var arrangementSummary: some View {
        HStack(spacing: 12) {
            ForEach(arrangement.summary(for: kind.gridKind), id: \.self) { part in
                Text(part)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(.thinMaterial, in: Capsule())
            }
            Text(visible.count == arranged.count
                ? "\(arranged.count) titles"
                : "\(arranged.count) of \(visible.count) titles")
                .font(.caption)
                .foregroundStyle(theme.dim)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("grid-arrangement-summary")
    }

    private var refreshFailedBar: some View {
        HStack(spacing: 24) {
            Label(theme.copy.loadFailedTitle, systemImage: "arrow.clockwise")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(theme.copy.tryAgain) { Task { await load() } }
                .buttonStyle(.bordered)
            Spacer(minLength: 0)
        }
    }

    /// System Menu beside the title (tvOS TabView screens don't always
    /// surface a trailing toolbar item the way iOS does).
    private var arrangeMenu: some View {
        Menu {
            Picker("Sort By", selection: $arrangement.sort) {
                ForEach(FinletTVGridSort.allCases) { option in
                    Label(option.title(for: kind.gridKind), systemImage: option.symbol)
                        .tag(option)
                }
            }
            .pickerStyle(.inline)

            let directions = arrangement.sort.directionTitles(for: kind.gridKind)
            Picker("Order", selection: $arrangement.reversed) {
                Label(directions.natural, systemImage: "arrow.down").tag(false)
                Label(directions.reversed, systemImage: "arrow.up").tag(true)
            }
            .pickerStyle(.inline)

            if offersTypeFilter {
                Picker("Show", selection: $arrangement.type) {
                    ForEach(FinletTVGridTypeFilter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
            }

            Toggle("Unwatched Only", isOn: $arrangement.unwatchedOnly)

            if genreFacets.count > 1 {
                Picker("Genre", selection: $arrangement.genre) {
                    Text("All Genres").tag(String?.none)
                    ForEach(genreFacets, id: \.self) { genre in
                        Text(genre).tag(String?.some(genre))
                    }
                }
                .pickerStyle(.inline)
            }

            if arrangement != FinletTVGridArrangement() {
                Button("Clear Filters", systemImage: "xmark.circle") {
                    arrangement = FinletTVGridArrangement()
                }
            }
        } label: {
            Label(
                "Sort and Filter",
                systemImage: arrangement.isFiltered
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .accessibilityValue(arrangement.summary(for: kind.gridKind).joined(separator: ", "))
        .accessibilityIdentifier("grid-arrange-menu")
        // No focusSection here — it was stealing Escape restore away from the
        // opened poster and landing focus on a neighbour tile.
    }

    private func load(policy: CachePolicy = .useCache) async {
        guard let profileID = store.profile?.id,
              let requestID = gridState.begin(profileID: profileID) else { return }
        let result = await store.fetchItems(
            for: GridSpec(title: title, kind: kind.gridKind),
            policy: policy
        )
        guard !Task.isCancelled else { return }
        let visibleItems = (try? result.get()).map(store.visibleItems) ?? []
        gridState.finish(
            result,
            visibleItems: visibleItems,
            profileID: profileID,
            requestID: requestID,
            currentProfileID: store.profile?.id
        )
    }
}

struct FinletTVPosterGrid: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme
    @FocusState private var focusedItemID: String?
    @Namespace private var gridNS

    let items: [MediaItem]
    let widthKind: GridWidthCache.ScreenKind
    /// Search results must not become the automatic default focus.
    var claimsDefaultFocus: Bool = true
    /// Rows above the posters that scroll with them (Grid's title and Sort).
    var header: AnyView?
    /// The A–Z rail on the trailing edge: only in name order.
    var showsLetterIndex: Bool = false

    @State private var restoreState = FinletTVPosterGridRestoreState()
    @State private var prefetchedItemIDs = Set<String>()
    @State private var lastFocusedIndex: Int?
    @State private var pendingJumpFillTask: Task<Void, Never>?

    /// Six posters across, each filling its column: about 260 pt wide at
    /// 1080p, the poster size the Apple TV app's library grid uses, so titles
    /// get room for two readable lines.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 6)
    }

    /// Fetched at 600 px: a 260 pt poster is 520 px on a 4K TV before the
    /// focus lift. Prefetch must ask for the same URL or it warms nothing.
    private func posterURL(for item: MediaItem) -> URL? {
        store.imageURL(for: item, maxWidth: 600)
    }

    private var visibleItems: [MediaItem] { store.visibleItems(items) }

    private var defaultFocusID: String {
        FinletTVPosterGridFocusPolicy.defaultFocusID(
            restoreID: restoreState.targetID,
            rememberedID: navigation.focusRestoreID,
            itemIDs: visibleItems.map(\.id)
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
          HStack(spacing: 0) {
            ScrollView {
                if let header {
                    header
                        .padding(.horizontal, 80)
                        .padding(.top, 40)
                }
                LazyVGrid(columns: columns, spacing: 56) {
                    ForEach(visibleItems) { item in
                        FinletTVFocusablePoster(
                            item: item,
                            imageURL: posterURL(for: item),
                            localImageURL: store.localImageURL(for: item),
                            resumeFraction: store.resumeFraction(for: item.id),
                            isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                            isWatched: store.isPlayed(item),
                            isNew: store.showsNewBadge(item),
                            isFocusEnabled: restoreState.targetID == nil || restoreState.targetID == item.id,
                            focusedItemID: $focusedItemID
                        ) {
                            navigation.openDetail(itemID: item.id, rememberingFocus: true)
                        }
                        .contextMenu { FinletTVCardMenu(item: item) }
                        .id(item.id)
                    }
                }
                .padding(.leading, 80)
                .padding(.trailing, letterEntries.count > 1 ? 24 : 80)
                // Room for the focus lift on the first and last rows.
                .padding(.vertical, 40)
            }
            .focusSection()
            .focusScope(gridNS)
            .modifier(FinletTVPosterGridDefaultFocus(
                focusedItemID: $focusedItemID,
                targetID: defaultFocusID,
                enabled: claimsDefaultFocus || restoreState.targetID != nil
            ))
            .onAppear { prefetchArtwork() }
            .onChange(of: visibleItems.map(\.id)) { _, _ in
                prefetchedItemIDs.removeAll()
                lastFocusedIndex = nil
                pendingJumpFillTask?.cancel()
                pendingJumpFillTask = nil
                prefetchArtwork()
            }
            .onChange(of: store.profile?.id) { _, _ in
                prefetchedItemIDs.removeAll()
                lastFocusedIndex = nil
                pendingJumpFillTask?.cancel()
                pendingJumpFillTask = nil
                prefetchArtwork()
            }
            .onChange(of: focusedItemID) { _, newID in focusChanged(to: newID) }
            #if DEBUG
            .task {
                guard widthKind == .grid, FinletTVLaunchHooks.gridPerfEnabled else { return }
                await traverseGrid(proxy: proxy)
            }
            #endif
            .onAppear {
                // Opening a library from a mid-row tile parks focus at that
                // screen X — often Aristocats. Claim the first poster unless
                // we are restoring an Escape target.
                guard restoreState.targetID == nil, claimsDefaultFocus,
                      let first = visibleItems.first?.id else { return }
                focusedItemID = first
            }
            .onChange(of: navigationPathCount) { oldCount, newCount in
                guard newCount < oldCount, let id = navigation.focusRestoreID else { return }
                restoreFocus(to: id, proxy: proxy)
            }

            if letterEntries.count > 1 {
                FinletTVLetterRail(entries: letterEntries) { entry in
                    jump(to: entry.itemID, proxy: proxy)
                }
                .padding(.trailing, 32)
            }
          }
        }
    }

    private var letterEntries: [FinletTVLetterEntry] {
        showsLetterIndex ? FinletTVGridLetterIndex.entries(for: visibleItems) : []
    }

    /// Select on a letter: scroll its first title to the top and move focus
    /// onto it, so the next swipe continues from there.
    private func jump(to itemID: String, proxy: ScrollViewProxy) {
        proxy.scrollTo(itemID, anchor: .top)
        Task { @MainActor in
            for _ in 0..<10 {
                focusedItemID = itemID
                try? await Task.sleep(for: .milliseconds(50))
                if focusedItemID == itemID { break }
            }
        }
    }

    private var navigationPathCount: Int {
        switch navigation.selection {
        case .home: return navigation.homePath.count
        case .browse: return navigation.browsePath.count
        case .liveTV: return navigation.liveTVPath.count
        case .search: return navigation.searchPath.count
        case .saved: return navigation.savedPath.count
        case .settings: return navigation.settingsPath.count
        }
    }

    private func prefetchArtwork() {
        guard !store.offline else { return }
        let nearby = FinletTVPosterPrefetchPolicy.items(near: focusedItemID, in: visibleItems)
        let urls = nearby.compactMap { item -> URL? in
            guard !prefetchedItemIDs.contains(item.id),
                  store.localImageURL(for: item) == nil,
                  let url = posterURL(for: item) else { return nil }
            prefetchedItemIDs.insert(item.id)
            return url
        }
        ImageLoader.shared.prefetch(urls)
    }

    private func focusChanged(to id: String?) {
        guard let id, let index = visibleItems.firstIndex(where: { $0.id == id }) else { return }
        pendingJumpFillTask?.cancel()
        pendingJumpFillTask = nil
        let isJump = lastFocusedIndex.map { FinletTVPosterPrefetchPolicy.isJump(from: $0, to: index) } ?? false
        lastFocusedIndex = index
        if isJump {
            pendingJumpFillTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                prefetchArtwork()
            }
        } else {
            prefetchArtwork()
        }
    }

    #if DEBUG
    @MainActor
    private func traverseGrid(proxy: ScrollViewProxy) async {
        let itemIDs = visibleItems.map(\.id)
        let count = itemIDs.count
        let smooth = CommandLine.arguments.contains("--mt-grid-perf-smooth")
        FinletTVLaunchHooks.gridPerfLog("item count=\(count) mode=\(smooth ? "smooth" : "jump") time=\(ProcessInfo.processInfo.systemUptime)")
        guard count > 100 else {
            FinletTVLaunchHooks.gridPerfLog("error=need at least 101 items")
            return
        }
        do {
            let checkpoints = smooth ? Array(stride(from: 0, through: 100, by: 5)) : [0, 50, count - 1]
            for index in checkpoints {
                try await Task.sleep(for: smooth ? .milliseconds(100) : .seconds(2))
                try Task.checkCancellation()
                let id = itemIDs[index]
                if smooth {
                    withAnimation(.linear(duration: 0.45)) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                } else {
                    proxy.scrollTo(id, anchor: .top)
                }
                try await Task.sleep(for: smooth ? .milliseconds(450) : .milliseconds(150))
                focusedItemID = id
                try await Task.sleep(for: .milliseconds(50))
                FinletTVLaunchHooks.gridPerfLog("checkpoint index=\(index) focus=\(focusedItemID == id ? "yes" : "no") time=\(ProcessInfo.processInfo.systemUptime)")
            }
            try await Task.sleep(for: smooth ? .seconds(1) : .seconds(2))
            FinletTVLaunchHooks.gridPerfLog("completion time=\(ProcessInfo.processInfo.systemUptime)")
        } catch {
            FinletTVLaunchHooks.gridPerfLog("error=\(error)")
        }
    }
    #endif

    /// Menu/Escape from detail must land on the opened poster, not a neighbour. Briefly make only that poster focusable so screen-position
    /// restore cannot park on a mid-row tile.
    private func restoreFocus(to id: String, proxy: ScrollViewProxy) {
        guard let attempt = restoreState.begin(
            requestedID: id,
            rememberedID: navigation.focusRestoreID,
            itemIDs: visibleItems.map(\.id)
        ), let targetID = restoreState.targetID else { return }
        focusedItemID = targetID
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard restoreState.isCurrent(attempt) else { return }
            proxy.scrollTo(targetID, anchor: .center)
            for _ in 0..<24 {
                guard restoreState.isCurrent(attempt) else { return }
                focusedItemID = targetID
                try? await Task.sleep(for: .milliseconds(60))
                guard restoreState.isCurrent(attempt) else { return }
                if focusedItemID == targetID { break }
            }
            try? await Task.sleep(for: .milliseconds(400))
            restoreState.finish(attempt)
        }
    }
}

enum FinletTVPosterPrefetchPolicy {
    static let windowSize = 30
    private static let lookbehind = 10

    static func isJump(from previous: Int, to current: Int) -> Bool {
        abs(current - previous) >= windowSize / 2
    }

    static func items(near focusedID: String?, in items: [MediaItem]) -> [MediaItem] {
        guard !items.isEmpty else { return [] }
        let index = items.firstIndex(where: { $0.id == focusedID }) ?? 0
        let start = min(max(index - lookbehind, 0), max(items.count - windowSize, 0))
        return Array(items[start..<min(start + windowSize, items.count)])
    }
}

struct FinletTVPosterGridRestoreState {
    private(set) var targetID: String?
    private var attemptID: UUID?

    mutating func begin(requestedID: String, rememberedID: String?, itemIDs: [String]) -> UUID? {
        let target = FinletTVPosterGridFocusPolicy.defaultFocusID(
            restoreID: requestedID,
            rememberedID: rememberedID,
            itemIDs: itemIDs
        )
        guard !target.isEmpty else {
            targetID = nil
            attemptID = nil
            return nil
        }
        let attempt = UUID()
        targetID = target
        attemptID = attempt
        return attempt
    }

    func isCurrent(_ attempt: UUID) -> Bool { attemptID == attempt }

    mutating func finish(_ attempt: UUID) {
        guard isCurrent(attempt) else { return }
        targetID = nil
        attemptID = nil
    }
}

enum FinletTVPosterGridFocusPolicy {
    static func claimsDefaultFocus(for kind: GridWidthCache.ScreenKind) -> Bool {
        kind != .search
    }

    static func defaultFocusID(
        restoreID: String?,
        rememberedID: String?,
        itemIDs: [String]
    ) -> String {
        if let restoreID, itemIDs.contains(restoreID) { return restoreID }
        if let rememberedID, itemIDs.contains(rememberedID) { return rememberedID }
        return itemIDs.first ?? ""
    }
}

/// Conditionally applies `.defaultFocus` so Search results do not claim
/// focus when the grid first appears — only Browse/Home grids, or an Escape
/// restore, should.
private struct FinletTVPosterGridDefaultFocus: ViewModifier {
    var focusedItemID: FocusState<String?>.Binding
    let targetID: String
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled, !targetID.isEmpty {
            content.defaultFocus(focusedItemID, targetID, priority: .userInitiated)
        } else {
            content
        }
    }
}

/// Poster whose `.focused` / button style sit on the same `Button` — applying
/// `.focused` outside shared `PosterCard` left Select and the focus ring on
/// different cells.
///
/// Borderless, not `.card`: the card style drew a grey platter behind the
/// art AND the caption, so every poster sat on a plate whose height followed
/// its title. Borderless lifts only the art (`.hoverEffect(.highlight)`
/// is the system's lift, sheen and parallax) and leaves a clean caption on the
/// canvas, the way the Apple TV app lays out a library.
private struct FinletTVFocusablePoster: View {
    @Environment(\.theme) private var theme

    let item: MediaItem
    let imageURL: URL?
    let localImageURL: URL?
    let resumeFraction: Double?
    let isDimmed: Bool
    let isWatched: Bool
    let isNew: Bool
    let isFocusEnabled: Bool
    var focusedItemID: FocusState<String?>.Binding
    let onTap: () -> Void

    private var subLine: String {
        var parts: [String] = []
        if let year = item.productionYear { parts.append(String(year)) }
        if let rating = item.officialRating, !rating.isEmpty { parts.append(rating) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onTap) {
            // 28 pt: clear of the art's focus lift, which grows it ~5%.
            VStack(alignment: .leading, spacing: 28) {
                ItemImageView(
                    remoteURL: imageURL,
                    localURL: localImageURL,
                    seedText: item.seriesName ?? item.name,
                    aspect: Metrics.posterAspect,
                    blurHash: item.primaryBlurHash
                )
                .overlay(alignment: .bottom) {
                    if let resumeFraction, resumeFraction > 0, !isDimmed {
                        KidProgressBar(fraction: resumeFraction, height: 8)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 14)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isWatched, !isDimmed {
                        WatchedBadge(size: 30, usesGlassChrome: true)
                            .padding(10)
                    } else if isNew, !isDimmed {
                        NewBadge()
                            .padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.posterRadius, style: .continuous))
                .opacity(isDimmed ? 0.55 : 1)
                .hoverEffect(.highlight)

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.text)
                        // Two lines held for every title so rows stay level.
                        .lineLimit(2, reservesSpace: true)
                    if !subLine.isEmpty {
                        Text(subLine)
                            .font(.caption2)
                            .foregroundStyle(theme.dim)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isDimmed ? 0.55 : 1)
            }
        }
        .buttonStyle(.borderless)
        .focused(focusedItemID, equals: item.id)
        // Not `.focusable(_:)`: on a Button that adds a second focusable
        // layer, focus lands on the wrapper and Select never reaches the
        // Button, so no grid poster opened Detail. A disabled Button is
        // skipped by the focus engine the same way during a restore.
        .disabled(!isFocusEnabled)
        .accessibilityLabel(item.name)
        .accessibilityIdentifier("grid-poster-\(item.id)")
    }
}

/// The A–Z rail beside a name-ordered grid: one compact button per
/// letter present, its own focus section so a swipe right off the last
/// column lands on it and a swipe left returns to the posters. Select jumps.
struct FinletTVLetterRail: View {
    let entries: [FinletTVLetterEntry]
    let onSelect: (FinletTVLetterEntry) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(entries) { entry in
                Button {
                    onSelect(entry)
                } label: {
                    Text(entry.letter)
                }
                .buttonStyle(FinletTVLetterButtonStyle())
                .accessibilityLabel("Jump to \(entry.letter)")
                .accessibilityIdentifier("grid-letter-\(entry.letter)")
            }
        }
        .frame(maxHeight: .infinity)
        .focusSection()
    }
}

private struct FinletTVLetterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FinletTVLetterLabel(configuration: configuration)
    }
}

private struct FinletTVLetterLabel: View {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.theme) private var theme
    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .font(.system(size: 24, weight: .bold, design: .rounded))
            .foregroundStyle(isFocused ? Color.black : theme.dim)
            .frame(width: 52, height: 32)
            .background {
                if isFocused {
                    Capsule().fill(Color.white)
                }
            }
            .scaleEffect(isFocused ? 1.25 : (configuration.isPressed ? 0.95 : 1))
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}
