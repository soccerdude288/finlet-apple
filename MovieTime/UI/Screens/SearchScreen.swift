import SwiftUI

// MARK: - SearchScreen
// Big rounded search field; tag-chip suggestions when empty; debounced
// results in the uniform poster grid.

struct SearchScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // The text field binds LOCAL state so every keystroke re-renders only
    // this screen; the query mirrors into the store (per-section UI state)
    // on debounce-commit, alongside the results. The store copy is what
    // survives the section's stack being parked — this screen hydrates from
    // it on appear, so a restored Search → grid → detail trail comes back
    // with its query and results intact.
    @State private var query = ""
    @State private var hydrated = false
    @State private var isSearching = false
    /// Hardware ⌘F lands here (via store.pendingSearchFocus).
    @FocusState private var searchFieldFocused: Bool
    @State private var failed = false
    /// A re-run over still-visible stale results failed — inline chip only.
    @State private var refreshFailed = false
    #if os(iOS)
    /// Voice search: partial transcripts stream into `query`,
    /// riding the same debounce as typing. iOS only — tvOS keyboards have
    /// system dictation.
    @StateObject private var voice = VoiceSearchController()
    @ScaledMetric(relativeTo: .body) private var micScale: CGFloat = 1
    @State private var showMicPlaybackHint = false
    @State private var micHintToken = 0
    @State private var listeningPulse = false
    #endif

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var voiceFeedbackVisible: Bool {
        #if os(iOS)
        voice.isListening || voice.issue != nil
        #else
        false
        #endif
    }

    /// Measured grid width — real cell widths kill the `.adaptive` +
    /// fixed-poster ragged gutters. Seeded from the session cache
    /// so a fresh mount skips the one-frame `.adaptive` pop.
    @State private var gridWidth: CGFloat = GridWidthCache.width(for: .search)

    /// Exact columns for the measured width; `.adaptive` fallback until the
    /// first layout pass reports one (see GridScreen).
    private var gridLayout: (columns: [GridItem], cellWidth: CGFloat?) {
        guard gridWidth > 0 else {
            return ([GridItem(.adaptive(minimum: theme.posterWidth), spacing: Metrics.gridGap)], nil)
        }
        let layout = PosterGridLayout.columns(
            availableWidth: gridWidth, minCardWidth: theme.posterWidth, gap: Metrics.gridGap
        )
        return (
            Array(
                repeating: GridItem(.fixed(layout.cellWidth), spacing: Metrics.gridGap, alignment: .top),
                count: layout.count
            ),
            layout.cellWidth
        )
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // Full-width zero-height probe for the available grid width
                // (a fixed-column LazyVGrid hugs; see GridScreen).
                Color.clear
                    .frame(height: 0)
                    .frame(maxWidth: .infinity)
                    .measureWidth($gridWidth)

                searchField
                    .padding(.bottom, theme.mode == .kid && voiceFeedbackVisible ? 16 : 28)

                #if os(iOS)
                if theme.mode == .kid {
                    kidVoiceFeedback
                        .padding(.bottom, 28)
                }
                #endif

                if trimmedQuery.isEmpty {
                    suggestions
                } else if failed {
                    failedState
                } else if isSearching, visibleResults.isEmpty {
                    loadingView
                } else if visibleResults.isEmpty {
                    emptyState
                } else {
                    // Stale results stay visible while a new query runs —
                    // a small inline spinner beats a full-grid flicker.
                    if isSearching {
                        HStack(spacing: 10) {
                            ProgressView().tint(theme.accent)
                            Text(theme.copy.searching)
                                .font(theme.body(14, weight: .semibold))
                                .foregroundColor(theme.dim)
                        }
                        .padding(.bottom, 14)
                    } else if refreshFailed {
                        // The re-run never reached the server; the stale
                        // results stay up with an additive retry chip.
                        RefreshFailedChip {
                            Task { await runSearch(trimmedQuery) }
                        }
                        .padding(.bottom, 14)
                    }
                    let layout = gridLayout
                    LazyVGrid(columns: layout.columns, spacing: Metrics.gridGap) {
                        ForEach(visibleResults) { item in
                            PosterCard(
                                item: item,
                                imageURL: store.imageURL(for: item),
                                localImageURL: store.localImageURL(for: item),
                                resumeFraction: store.resumeFraction(for: item.id),
                                downloadPhase: store.downloadState(for: item)?.phase,
                                downloadProgress: store.downloadState(for: item)?.progress ?? 0,
                                isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                                width: layout.cellWidth,
                                onTap: { open(item) }
                            )
                        }
                    }
                }

                Spacer(minLength: 50)
            }
            .padding(.horizontal, Metrics.contentPadding)
            .padding(.top, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.bg)
        // Remember the measured width so the NEXT mount renders exact
        // columns from its first frame.
        .onChange(of: gridWidth) { GridWidthCache.note($0, for: .search) }
        .onAppear {
            // Hydrate the local field from the committed store query once,
            // so a restored section comes back with its search intact.
            if !hydrated {
                query = store.searchQuery
                hydrated = true
            }
            consumePendingSearchFocus()
            #if os(iOS)
            voice.refreshAvailability()
            #endif
        }
        // ⌘F while this screen is already mounted.
        .onChange(of: store.pendingSearchFocus) { pending in
            if pending { consumePendingSearchFocus() }
        }
        .task(id: trimmedQuery) {
            // Skip the pre-hydration pass — it would clobber a committed
            // query/results with the field's initial "".
            guard hydrated else { return }
            await runSearch(trimmedQuery)
        }
        .task(id: suggestionSignature) {
            guard kidTiles else { return }
            await store.sampleBrowseFacets(suggestionKinds)
        }
        #if os(iOS)
        // Voice results ride the same debounced pipeline as typing.
        .onReceive(voice.$transcript) { text in
            guard voice.isListening, !text.isEmpty else { return }
            query = text
        }
        .onChange(of: voice.isListening) { listening in
            listeningPulse = listening && !reduceMotion
        }
        .onDisappear { voice.stop() }
        #endif
    }

    // MARK: Search field

    private var searchField: some View {
        HStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(theme.dim)

            TextField(theme.copy.searchPlaceholder, text: $query)
                .font(theme.display(22, weight: .medium))
                .foregroundColor(theme.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFieldFocused)
                .padding(.vertical, 18)

            #if os(iOS)
            if theme.mode == .kid {
                kidMicButton
            } else {
                VoiceSearchMicButton(
                    voice: voice,
                    identifier: "search-mic",
                    size: 22,
                    playbackActive: store.playerTarget != nil
                )
            }
            #endif

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 24))
                        .foregroundColor(theme.dim)
                        // Keep the glyph compact while giving kids a 60pt target.
                        .frame(width: theme.mode == .kid ? 60 : 44,
                               height: theme.mode == .kid ? 60 : 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 22)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(theme.surface)
        )
    }

    #if os(iOS)
    @ViewBuilder private var kidVoiceFeedback: some View {
        if voice.isListening {
            HStack(spacing: 18) {
                Image(systemName: "waveform")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundColor(theme.accent)
                    .scaleEffect(listeningPulse ? 1.16 : 0.88)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.65).repeatForever(autoreverses: true), value: listeningPulse)
                    .frame(width: 64, height: 64)
                Text(theme.copy.voiceSearchListening)
                    .font(theme.display(23, weight: .semibold))
                    .foregroundColor(theme.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 22).fill(theme.card))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("kid-voice-listening")
        } else if let issue = voice.issue {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 18) {
                    Image(systemName: issue == .retry ? "mic.slash.fill" : "person.crop.circle.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(issue == .retry ? theme.copy.voiceSearchRetryTitle : theme.copy.voiceSearchHelpTitle)
                            .font(theme.display(22, weight: .semibold))
                            .foregroundColor(theme.text)
                        Text(issue == .retry ? theme.copy.voiceSearchRetryHint : theme.copy.voiceSearchHelpHint)
                            .font(theme.body(16, weight: .medium))
                            .foregroundColor(theme.dim)
                    }
                }
                if issue == .retry {
                    Button {
                        guard store.playerTarget == nil else { return }
                        voice.toggle()
                    } label: {
                        Label(theme.copy.voiceSearchTryAgain, systemImage: "arrow.clockwise")
                            .font(theme.display(20, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 64)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.playerTarget != nil)
                    .accessibilityIdentifier("kid-voice-retry")
                } else {
                    Button {
                        searchFieldFocused = false
                        store.switchSection(.browse, restoring: false)
                    } label: {
                        Label(theme.copy.voiceSearchBrowse, systemImage: "square.grid.2x2.fill")
                            .font(theme.display(20, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 76)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("kid-voice-browse")
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22).fill(theme.card))
            .accessibilityIdentifier("kid-voice-help")
        }
    }

    private var kidMicButton: some View {
        Group {
            if voice.visible {
                Button {
                    if !VoiceSearchAvailability.captureAllowed(playbackActive: store.playerTarget != nil) {
                        let line = theme.copy.voiceSearchDuringPlayback
                        Announce.post(line)
                        withAnimation(.easeOut(duration: 0.18)) { showMicPlaybackHint = true }
                        micHintToken += 1
                        let token = micHintToken
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            guard token == micHintToken else { return }
                            withAnimation(.easeIn(duration: 0.18)) { showMicPlaybackHint = false }
                        }
                    } else {
                        voice.toggle()
                    }
                } label: {
                    Image(systemName: voice.isListening ? "mic.fill" : "mic")
                        .font(.system(size: 22 * micScale, weight: .semibold))
                        .foregroundColor(voice.isListening ? theme.accent : theme.dim)
                        .opacity(store.playerTarget != nil ? 0.4 : 1)
                        .frame(minWidth: 60, minHeight: 60)
                        .contentShape(Rectangle())
                }
                .overlay(alignment: .top) {
                    if showMicPlaybackHint {
                        Text(theme.copy.voiceSearchDuringPlayback)
                            .font(theme.body(12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Palette.scrim(0.85)))
                            .fixedSize()
                            .offset(y: -30)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .accessibilityLabel(voice.isListening ? "Stop listening" : "Search by voice")
                .accessibilityHint(store.playerTarget != nil ? theme.copy.voiceSearchDuringPlayback : "")
                .accessibilityIdentifier("search-mic")
            }
        }
    }
    #endif

    // MARK: Suggestions (empty query)

    private var kidTiles: Bool { theme.mode == .kid && !store.profileIsGrownUp }

    private var candidateGenres: [String] {
        Array(store.libraryFilters.genres.prefix(8))
    }

    private var suggestionKinds: [GridKind] {
        candidateGenres.map { .genre($0) }
    }

    private var suggestionSignature: String {
        [store.activeServerID ?? "", store.profile?.id ?? "",
         candidateGenres.joined(separator: "|"),
         String(store.offline), String(store.settings.ratingLimitOn),
         store.kidRatings[store.profile?.id ?? ""]?.rawValue ?? KidRating.pg.rawValue,
         String(kidTiles)].joined(separator: "#")
    }

    @ViewBuilder
    private var suggestions: some View {
        if kidTiles {
            let representatives = store.browseRepresentatives(for: suggestionKinds)
            let shown = candidateGenres.compactMap { genre -> (String, MediaItem)? in
                let kind = GridKind.genre(genre)
                guard let item = representatives[kind.keyToken] else { return nil }
                if store.offline && store.downloadState(for: item)?.phase != .done { return nil }
                return (genre, item)
            }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Try one of these")
                        .font(theme.display(27, weight: .semibold))
                        .foregroundColor(theme.text)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: 18)],
                        spacing: 18
                    ) {
                        ForEach(shown, id: \.0) { genre, item in
                            suggestionTile(name: genre, item: item)
                        }
                    }
                }
            }
        } else if !candidateGenres.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                Text("Try one of these")
                    .font(theme.display(27, weight: .semibold))
                    .foregroundColor(theme.text)

                TagWrapLayout(spacing: theme.mode == .kid ? 16 : 12) {
                    // Real genres from the server, so every suggestion has results.
                    ForEach(candidateGenres, id: \.self) { genre in
                        TagChip(name: genre) {
                            speak(genre)
                            store.go(.grid(GridSpec(title: genre, kind: .genre(genre))))
                        }
                    }
                }
            }
        }
    }

    private func suggestionTile(name: String, item: MediaItem) -> some View {
        Button {
            speak(name)
            store.go(.grid(GridSpec(title: name, kind: .genre(name))))
        } label: {
            GeometryReader { geometry in
                ItemImageView(
                    remoteURL: store.imageURL(for: item),
                    localURL: store.localImageURL(for: item),
                    seedText: item.name,
                    aspect: geometry.size.width / max(geometry.size.height, 1),
                    blurHash: item.primaryBlurHash
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 142)
            .clipped()
            .overlay(alignment: .bottom) {
                Text(name)
                    .font(theme.display(21, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(name)
    }

    // MARK: Results

    private var visibleResults: [MediaItem] {
        store.visibleItems(store.searchResults)
    }

    private func runSearch(_ term: String) async {
        guard !term.isEmpty else {
            store.searchQuery = ""
            store.searchResults = []
            isSearching = false
            failed = false
            refreshFailed = false
            return
        }
        isSearching = true
        // Starting a (re)try clears the failed surface immediately, so the
        // CTA visibly responds with the loading state.
        failed = false
        refreshFailed = false
        // Debounce: wait out fast typing; the task is cancelled when `query`
        // changes, so only the latest term reaches the store.
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        // Debounce-commit: only now does the query mirror into the store
        // (keystroke-level writes would re-render every store observer).
        store.searchQuery = term
        let result = await store.fetchSearch(term)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let found):
            store.searchResults = found
        case .failure:
            // Failed ≠ empty: the query never reached the server. Full-bleed
            // only when there's nothing cached to show; stale results stay
            // up with the inline chip instead.
            failed = visibleResults.isEmpty
            refreshFailed = !visibleResults.isEmpty
        }
        isSearching = false
    }

    private var loadingView: some View {
        HStack {
            Spacer()
            ProgressView()
                .progressViewStyle(.circular)
                .tint(theme.accent)
                .scaleEffect(1.4)
            Spacer()
        }
        .padding(.vertical, 80)
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: store.offline ? "wifi.slash" : "magnifyingglass",
            title: theme.copy.searchEmptyTitle,
            hint: theme.copy.searchEmptyHint
        )
    }

    /// Failed ≠ empty: the search never reached the server — offer a retry.
    private var failedState: some View {
        EmptyStateView(
            icon: "wifi.exclamationmark",
            title: theme.copy.loadFailedTitle,
            hint: theme.copy.loadFailedHint,
            ctaLabel: theme.copy.tryAgain
        ) {
            Task { await runSearch(trimmedQuery) }
        }
    }

    /// Focus the field for a pending ⌘F and clear the flag. The focus set is
    /// deferred a tick so a freshly mounted screen's field exists before the
    /// keyboard focus lands; the flag clears async (never mutate published
    /// state inside a view update).
    private func consumePendingSearchFocus() {
        guard store.pendingSearchFocus else { return }
        DispatchQueue.main.async {
            store.pendingSearchFocus = false
            searchFieldFocused = true
        }
    }

    private func open(_ item: MediaItem) {
        speak(item.name)
        store.go(.detail(item))
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}
