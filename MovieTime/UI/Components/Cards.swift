import SwiftUI

// MARK: - Card press style (scale 0.96, per design "Card press = scale 0.96")

public struct CardPressStyle: ButtonStyle {
    public var enabled: Bool

    public init(enabled: Bool = true) {
        self.enabled = enabled
    }

    public func makeBody(configuration: Configuration) -> some View {
        // Reduce Motion: no press scale — the haptic still confirms the tap.
        let scales = enabled && !UIAccessibility.isReduceMotionEnabled
        return configuration.label
            .scaleEffect(configuration.isPressed && scales ? 0.96 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                // Gentle haptic on press-down — covers cards, pills, chips,
                // and arrows centrally since they all use this style.
                if pressed && enabled { Haptics.lightTap() }
            }
    }
}

// MARK: - Unavailable-card feedback (offline wiggle + hint)

// The wiggle reuses the shared ShakeEffect (UI/Components/Controls.swift)
// with a smaller travel for a gentler nudge.

/// Brief "Needs the internet" bubble shown on a dimmed card after a tap.
/// Internal (not private): the phone cards share it.
struct UnavailableHintBubble: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(AppCopy.needsInternet)
            .font(theme.body(13, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Palette.scrim(0.85)))
            // Reduce Motion: plain cross-fade, no scale pop.
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
    }
}

/// Tapping an unavailable (offline-dimmed) card answers with a wiggle, a
/// soft haptic, a brief "Needs the internet" bubble, and the same line read
/// aloud. VoiceOver users get the reason as an announcement (they can't see
/// the bubble); the wiggle respects Reduce Motion; `hideToken` versions the
/// 2s auto-hide so a second tap's bubble isn't cut short by the FIRST tap's
/// scheduled hide. Shared by the iPad and iPhone card sets (TVCards has the
/// haptic-free `tvSignalUnavailable` twin).
@MainActor
func signalUnavailable(shakes: Binding<CGFloat>, hint: Binding<Bool>, hideToken: Binding<Int>) {
    Haptics.softNudge()
    if !UIAccessibility.isReduceMotionEnabled {
        withAnimation(.easeInOut(duration: 0.45)) { shakes.wrappedValue += 1 }
    }
    // Reduce Motion: plain fade-in instead of the spring pop.
    if UIAccessibility.isReduceMotionEnabled {
        withAnimation(.easeOut(duration: 0.2)) { hint.wrappedValue = true }
    } else {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { hint.wrappedValue = true }
    }
    ReadAloud.shared.speak(AppCopy.needsInternet)
    Announce.post(AppCopy.needsInternet)
    hideToken.wrappedValue += 1
    let token = hideToken.wrappedValue
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        // A newer tap re-armed the bubble — its own hide is coming.
        guard hideToken.wrappedValue == token else { return }
        withAnimation(.easeOut(duration: 0.25)) { hint.wrappedValue = false }
    }
}

// MARK: - Shared card pieces

/// Bottom gradient scrim with title + sub line, matching prototype PosterArt's
/// overlaid text (linear-gradient to top, rgba(0,0,0,.55) → clear at 55%).
/// The ONE scrim — iPad, iPhone, and TV cards all render this with their own
/// type sizes/padding. Text clamps at `AppFont.cardMaxScale` (art-locked).
public struct CardScrim: View {
    @Environment(\.theme) private var theme

    public var title: String
    public var sub: String?
    /// Title / sub point sizes + padding, per platform.
    public var titleSize: CGFloat
    public var subSize: CGFloat
    public var hPad: CGFloat
    public var bPad: CGFloat

    public init(
        title: String,
        sub: String? = nil,
        titleSize: CGFloat = 21,
        subSize: CGFloat = 13,
        hPad: CGFloat = 16,
        bPad: CGFloat = 16
    ) {
        self.title = title
        self.sub = sub
        self.titleSize = titleSize
        self.subSize = subSize
        self.hPad = hPad
        self.bPad = bPad
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Spacer(minLength: 0)
            Text(title)
                .font(theme.display(titleSize, weight: .semibold, cap: AppFont.cardMaxScale))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .shadow(color: .black.opacity(0.4), radius: 5, y: 2)
            if let sub, !sub.isEmpty {
                Text(sub)
                    .font(theme.body(subSize, weight: .semibold, cap: AppFont.cardMaxScale))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, hPad)
        .padding(.bottom, bPad)
        .background(
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.55), location: 0),
                    .init(color: .clear, location: 0.55),
                ],
                startPoint: .bottom,
                endPoint: .top
            )
        )
    }
}

/// How much wider an opt-in (`usesDynamicTypeCaption`) card draws itself
/// at accessibility type sizes.
///
/// The opt-in caption is bounded at `accessibility1`, so it never outgrows
/// its card — but the card itself never grew, and a 102pt phone poster
/// holds about six characters of a 25pt caption per line. That is the
/// narrow strip of large type beside small art. The card widens with the
/// caption instead: `.subheadline` is 15pt at the default size and 25pt at
/// `accessibility1`, and the factor sits a little under that 25/15 so a
/// thumb row (208pt → 333pt) still fits a 375pt phone inside its margins.
/// One step at the accessibility boundary, the same shape as
/// `FinletProfilePicker`'s tiles, rather than a curve nobody can predict.
///
/// The shipping app never sets `usesDynamicTypeCaption`, so its cards keep
/// `theme.posterWidth` / `theme.thumbWidth` exactly. The TV fork does opt
/// in; if tvOS ever reports an accessibility size its tiles widen the same
/// way, which is the intended behaviour. A caller-passed width (the poster
/// grid's cell) is that caller's layout and is honoured as given.
public enum CardDynamicTypeWidth {
    public static let accessibilityScale: CGFloat = 1.6

    public static func scale(for size: DynamicTypeSize) -> CGFloat {
        size.isAccessibilitySize ? accessibilityScale : 1
    }

    /// `token` scaled for `size` — the resolved width of an opt-in card
    /// that was given no explicit width.
    public static func width(token: CGFloat, for size: DynamicTypeSize) -> CGFloat {
        token * scale(for: size)
    }
}

/// Grown-up caption below card art (title + "year · rating") — the iPad
/// version of the mode-branched anatomy PhoneCards/TVCards already had.
struct CardCaption: View {
    @Environment(\.theme) private var theme
    #if os(tvOS)
    /// The enclosing card button's focus (a Button label sees it).
    @Environment(\.isFocused) private var isFocused
    #endif

    var title: String
    var sub: String?
    var titleSize: CGFloat = 15
    var subSize: CGFloat = 13
    var titleLines: Int = 1
    var usesDynamicTypeCaption: Bool = false

    var body: some View {
        #if os(tvOS)
        if usesDynamicTypeCaption {
            tvCaption
        } else {
            standardCaption
        }
        #else
        standardCaption
        #endif
    }

    #if os(tvOS)
    /// tvOS, 10 ft: every card in a row gets the same caption
    /// height — two title lines and one sub line are always reserved, so a
    /// one-line title no longer shortens its card and the row reads as a
    /// ragged edge. The caption is dimmed at rest and goes full strength
    /// with the art's focus lift, so the focused card reads from the sofa.
    private var tvCaption: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(theme.text)
                .lineLimit(2, reservesSpace: true)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            Text(sub ?? " ")
                .font(.caption.weight(.medium))
                .foregroundColor(theme.dim)
                .lineLimit(1, reservesSpace: true)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .accessibilityHidden(sub == nil)
        }
        .opacity(isFocused ? 1 : 0.72)
        .offset(y: isFocused ? 6 : 0)
        .animation(.easeOut(duration: 0.18), value: isFocused)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    private var standardCaption: some View {
        VStack(alignment: .leading, spacing: 2) {
            if usesDynamicTypeCaption {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            } else {
                Text(title)
                    .font(theme.body(titleSize, weight: .semibold, cap: AppFont.cardMaxScale))
                    .foregroundColor(theme.text)
                    .lineLimit(titleLines)
            }
            if let sub, !sub.isEmpty {
                if usesDynamicTypeCaption {
                    Text(sub)
                        .font(.caption.weight(.medium))
                        .foregroundColor(theme.dim)
                        .lineLimit(2)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                } else {
                    Text(sub)
                        .font(theme.body(subSize, weight: .medium, cap: AppFont.cardMaxScale))
                        .foregroundColor(theme.dim)
                        .lineLimit(1)
                }
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The opt-in corner chrome: system Liquid Glass in place of the hand-rolled
/// scrim circle the badges and the thumb play circle draw by default. The
/// glass is a plain `.regular` — these are indicators on artwork, not
/// touch targets, so no `.interactive()` — and they carry no manual shadow,
/// because glass draws its own. The glyph on it is NOT hard-coded white:
/// the scrim guaranteed a dark backing, glass does not (over a gold poster
/// it reads pale), so the glass path lets the system pick the label colour
/// — that adaptation is what glass is for. `#available` is here because this file also
/// compiles into the 16-app and tvOS 16 targets; it is an OS gate only.
/// Reduce Transparency is the system's to honour and gets no fallback here.
private struct GlassCircleChrome: ViewModifier {
    var enabled: Bool

    /// True only when the caller opted in AND the OS can draw it — the two
    /// call sites below draw their scrim circle whenever this is false, so
    /// an opted-in badge on an older OS still has something behind its glyph.
    static func draws(_ enabled: Bool) -> Bool {
        if #available(iOS 26.0, tvOS 26.0, *) { return enabled }
        return false
    }

    func body(content: Content) -> some View {
        if enabled, #available(iOS 26.0, tvOS 26.0, *) {
            content.glassEffect(.regular, in: Circle())
        } else {
            content
        }
    }
}

/// The ONE download status badge for card corners — iPad (30), iPhone (23),
/// and TV (38) sizes via `size`. Queued shows the cloud glyph (the idle
/// download button owns arrow.down; the old arrow-down queued badge made
/// "waiting" and "not downloaded" read identically — DS M1).
public struct DownloadBadge: View {
    public var phase: DownloadPhase
    public var progress: Double
    public var size: CGFloat
    /// Opt-in (Finlet) path: the scrim circle becomes system glass. The
    /// `.done` green and `.failed` red stay solid on purpose — that colour
    /// is the state, and the file's own rule is that "saved" must never read
    /// like "watched".
    public var usesGlassChrome: Bool

    public init(
        phase: DownloadPhase,
        progress: Double = 0,
        size: CGFloat = 30,
        usesGlassChrome: Bool = false
    ) {
        self.phase = phase
        self.progress = progress
        self.size = size
        self.usesGlassChrome = usesGlassChrome
    }

    private var glyphSize: CGFloat { size * 0.43 }
    private var ringWidth: CGFloat { size * 0.1 }

    private var drawsGlass: Bool {
        GlassCircleChrome.draws(usesGlassChrome) && phase != .done && phase != .failed
    }

    /// The SF Symbol per phase — nil while downloading (the progress ring
    /// IS the state). One mapping, unit-tested: queued must be the cloud,
    /// never arrow.down (that's the idle download button's glyph), and
    /// paused gets its own glyph so "waiting" and "paused" never blur.
    public static func glyphName(for phase: DownloadPhase) -> String? {
        switch phase {
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        case .queued: return "cloud.fill"
        case .paused: return "pause.fill"
        case .downloading: return nil
        }
    }

    public var body: some View {
        ZStack {
            if !drawsGlass {
                Circle()
                    .fill(phase == .done
                        ? Palette.good
                        : (phase == .failed ? Palette.alert : Palette.scrim(0.75)))
            }
            if phase == .downloading {
                Circle()
                    .stroke(drawsGlass ? Color.primary.opacity(0.25) : Color.white.opacity(0.25), lineWidth: ringWidth)
                    .padding(size * 0.2)
                Circle()
                    .trim(from: 0, to: max(0.03, min(1, progress)))
                    .stroke(drawsGlass ? Color.primary : Color.white, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(size * 0.2)
            } else if let glyph = Self.glyphName(for: phase) {
                Image(systemName: glyph)
                    .font(.system(size: glyphSize, weight: .heavy))
                    // nil on the glass path: inherit the system's label colour.
                    .foregroundColor(drawsGlass ? nil : (phase == .done ? Brand.inkOnAccent : .white))
            }
        }
        .frame(width: size, height: size)
        .modifier(GlassCircleChrome(enabled: drawsGlass))
        .shadow(color: drawsGlass ? .clear : .black.opacity(0.35), radius: 5, y: 3)
        .accessibilityHidden(true)
    }
}

/// The ONE watched-state badge for card corners — a sibling of
/// DownloadBadge in the same visual language (dark scrim circle + white
/// check, vs the download-done GREEN circle), so "watched" and "saved"
/// never read as the same state. Sits in the top-LEADING corner
/// (DownloadBadge owns top-trailing).
public struct WatchedBadge: View {
    public var size: CGFloat
    /// Opt-in (Finlet) path: the scrim circle becomes system glass.
    public var usesGlassChrome: Bool

    public init(size: CGFloat = 30, usesGlassChrome: Bool = false) {
        self.size = size
        self.usesGlassChrome = usesGlassChrome
    }

    private var drawsGlass: Bool { GlassCircleChrome.draws(usesGlassChrome) }

    public var body: some View {
        ZStack {
            if !drawsGlass {
                Circle().fill(Palette.scrim(0.75))
            }
            Image(systemName: "checkmark")
                .font(.system(size: size * 0.43, weight: .heavy))
                // nil on the glass path: inherit the system's label colour.
                .foregroundColor(drawsGlass ? nil : .white)
        }
        .frame(width: size, height: size)
        .modifier(GlassCircleChrome(enabled: drawsGlass))
        .shadow(color: drawsGlass ? .clear : .black.opacity(0.35), radius: 5, y: 3)
        .accessibilityHidden(true)
    }
}

/// "New" marker for a title the server added recently and the viewer has
/// not watched (`AppStore.showsNewBadge`). Sits where `WatchedBadge` does —
/// the two never show together, since a watched title is not new to them.
public struct NewBadge: View {
    /// Point size of the label. tvOS reads from the couch, so it defaults
    /// larger there; the card's `.clipShape` trims it to the art's corner.
    public var fontSize: CGFloat

    public init(fontSize: CGFloat? = nil) {
        #if os(tvOS)
        self.fontSize = fontSize ?? 18
        #else
        self.fontSize = fontSize ?? 11
        #endif
    }

    public var body: some View {
        Text("NEW")
            .font(.system(size: fontSize, weight: .heavy, design: .rounded))
            .tracking(0.6)
            .foregroundColor(.white)
            .padding(.horizontal, fontSize * 0.6)
            .padding(.vertical, fontSize * 0.3)
            .background(Capsule().fill(Color.accentColor))
            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}

/// "Mark watched/unwatched" context menu — iOS only (this file compiles
/// into tvOS, where long-press context menus don't exist; tvOS marks from
/// the detail screen instead). `enabled: false` (kid PROFILE, or no
/// handler) leaves the view untouched so kid UI stays clean. Callers gate
/// `enabled` on profile IDENTITY (`store.profileIsGrownUp`), never on
/// `theme.mode` — the cosmetic "Grown-up look" grants nothing.
extension View {
    @ViewBuilder
    func markWatchedContextMenu(
        isWatched: Bool,
        enabled: Bool,
        copy: AppCopy,
        action: @escaping (Bool) -> Void
    ) -> some View {
        #if os(iOS)
        if enabled {
            contextMenu {
                Button {
                    action(!isWatched)
                } label: {
                    Label(
                        isWatched ? copy.markUnwatched : copy.markWatched,
                        systemImage: isWatched ? "minus.circle" : "checkmark.circle"
                    )
                }
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Dim + wifi-off overlay for items unavailable offline.
private struct OfflineDimOverlay: View {
    var showHint = false

    var body: some View {
        ZStack {
            Palette.scrim(0.5)
            VStack(spacing: 10) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                if showHint {
                    UnavailableHintBubble()
                }
            }
        }
    }
}

private func cardSubText(for item: MediaItem) -> String? {
    switch item.type {
    case .series:
        if let count = item.recursiveItemCount ?? item.childCount {
            return "\(count) episodes"
        }
        return nil
    case .episode:
        if let index = item.indexNumber, let minutes = item.runtimeMinutes {
            return "Ep \(index) · \(minutes) min"
        }
        return item.runtimeMinutes.map { "\($0) min" }
    default:
        return item.runtimeMinutes.map { "\($0) min" }
    }
}

/// Resume-bar sizes. tvOS draws them thicker: a 5 pt bar on a 10 ft
/// screen was a hairline. iOS keeps its sizes.
enum CardProgressMetrics {
    #if os(tvOS)
    static let posterHeight: CGFloat = 8
    static let thumbHeight: CGFloat = 8
    static let thumbInset: CGFloat = 14
    #else
    static let posterHeight: CGFloat = 6
    static let thumbHeight: CGFloat = 5
    static let thumbInset: CGFloat = 10
    #endif
}

/// Episode card title on a screen that already names the show (a series
/// page): the episode itself, "6. Stumpfest".
func cardEpisodeOwnTitle(for item: MediaItem) -> String {
    guard item.type == .episode else { return item.name }
    return item.indexNumber.map { "\($0). \(item.name)" } ?? item.name
}

/// Sub line under `cardEpisodeOwnTitle`: the runtime, "22 min".
func cardEpisodeOwnSubText(for item: MediaItem) -> String? {
    item.runtimeMinutes.map { "\($0) min" }
}

func cardEpisodeTitle(for item: MediaItem) -> String {
    guard item.type == .episode else { return item.name }
    if let series = item.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !series.isEmpty {
        return series
    }
    if let index = item.indexNumber {
        return "\(index). \(item.name)"
    }
    return item.name
}

func cardEpisodeSubText(for item: MediaItem) -> String? {
    guard item.type == .episode,
          let series = item.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines),
          !series.isEmpty
    else { return cardSubText(for: item) }

    var line = item.indexNumber.map { "\($0). \(item.name)" } ?? item.name
    if let minutes = item.runtimeMinutes {
        line += " · \(minutes) min"
    }
    return line
}

/// Grown-up caption line: "year · rating" (series: "N ep · rating") — the
/// same rule PhoneCards/TVCards use.
func cardCaptionSub(for item: MediaItem) -> String? {
    let bits: [String?]
    if item.isSeries {
        bits = [(item.recursiveItemCount ?? item.childCount).map { "\($0) ep" }, item.officialRating]
    } else {
        bits = [item.productionYear.map(String.init), item.officialRating]
    }
    let line = bits.compactMap { $0 }.joined(separator: " · ")
    return line.isEmpty ? nil : line
}

// MARK: - Card accessibility value

/// One spoken value string folding sub-text (episode count / runtime),
/// resume progress, and download phase — shared by all three card sets.
func cardAccessibilityValue(
    subText: String?,
    resumeFraction: Double?,
    downloadPhase: DownloadPhase?,
    downloadProgress: Double = 0,
    unavailable: Bool = false,
    watched: Bool = false,
    isNew: Bool = false
) -> String {
    var parts: [String] = []
    if let subText, !subText.isEmpty { parts.append(subText) }
    if watched { parts.append(AppCopy.watched) } else if isNew { parts.append("New") }
    if let resumeFraction, resumeFraction > 0 {
        parts.append("\(Int((min(1, resumeFraction)) * 100))% watched")
    }
    switch downloadPhase {
    case .done: parts.append("Saved for offline")
    case .downloading: parts.append("Saving, \(Int(min(1, max(0, downloadProgress)) * 100))%")
    case .queued: parts.append("Waiting to save")
    case .paused: parts.append("Download paused")
    case .failed: parts.append("Download failed")
    case nil: break
    }
    if unavailable { parts.append("Not available right now") }
    return parts.joined(separator: ", ")
}

#if os(tvOS)
/// tvOS card focus. From tvOS 17 the button is borderless and only the art
/// lifts (`TVCardArtFocus`), so the caption sits on the canvas under the
/// poster; `.card` drew a grey platter behind art and caption alike, whose
/// height followed each title. tvOS 16 keeps `.card`.
private struct TVCardButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(tvOS 17.0, *) {
            content.buttonStyle(.borderless)
        } else {
            content.buttonStyle(.card)
        }
    }
}

/// The system lift, sheen and parallax on a borderless card's artwork.
private struct TVCardArtFocus: ViewModifier {
    func body(content: Content) -> some View {
        if #available(tvOS 17.0, *) {
            content.hoverEffect(.highlight)
        } else {
            content
        }
    }
}
#endif

// MARK: - PosterCard (2:3 portrait poster)

public struct PosterCard: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public var item: MediaItem
    public var imageURL: URL?
    public var localImageURL: URL?
    public var resumeFraction: Double?
    public var downloadPhase: DownloadPhase?
    public var downloadProgress: Double
    public var isDimmed: Bool
    /// True → the top-leading watched check (`WatchedBadge`).
    public var isWatched: Bool
    /// True → the top-leading "NEW" capsule (`NewBadge`). Ignored while
    /// `isWatched` — the callers pass `store.showsNewBadge(item)`, which
    /// already excludes watched titles; this is the belt to that brace.
    public var isNew: Bool
    /// nil → the mode's token width (theme.posterWidth).
    public var width: CGFloat?
    /// False when the caller renders its own footer under the card (e.g. the
    /// Downloads tile) — the grown-up caption row would extend the card
    /// bounds and collide with overlays anchored to the caller's frame.
    /// The in-art scrim title renders instead so the name stays visible.
    public var showsCaption: Bool
    /// Opt-in path for Finlet's cards: semantic type, two lines, and a
    /// Dynamic Type bound instead of a hard font cap for the caption.
    public var usesDynamicTypeCaption: Bool
    /// nil follows the old Finlet opt-in path (`usesDynamicTypeCaption`) so
    /// existing callers keep their rendering unless they choose otherwise.
    public var usesGlassChrome: Bool
    public var onTap: () -> Void
    /// Non-nil → a "Mark watched/unwatched" context menu (iOS only); the
    /// Bool is the new watched state. Pass it only for grown-up PROFILES
    /// (`store.profileIsGrownUp`) — identity, not `theme.mode`.
    public var onToggleWatched: ((Bool) -> Void)?

    public init(
        item: MediaItem,
        imageURL: URL? = nil,
        localImageURL: URL? = nil,
        resumeFraction: Double? = nil,
        downloadPhase: DownloadPhase? = nil,
        downloadProgress: Double = 0,
        isDimmed: Bool = false,
        isWatched: Bool = false,
        isNew: Bool = false,
        width: CGFloat? = nil,
        showsCaption: Bool = true,
        usesDynamicTypeCaption: Bool = false,
        usesGlassChrome: Bool? = nil,
        onTap: @escaping () -> Void,
        onToggleWatched: ((Bool) -> Void)? = nil
    ) {
        self.item = item
        self.imageURL = imageURL
        self.localImageURL = localImageURL
        self.resumeFraction = resumeFraction
        self.downloadPhase = downloadPhase
        self.downloadProgress = downloadProgress
        self.isDimmed = isDimmed
        self.isWatched = isWatched
        self.isNew = isNew
        self.width = width
        self.showsCaption = showsCaption
        self.usesDynamicTypeCaption = usesDynamicTypeCaption
        self.usesGlassChrome = usesGlassChrome ?? usesDynamicTypeCaption
        self.onTap = onTap
        self.onToggleWatched = onToggleWatched
    }

    @State private var unavailableShakes: CGFloat = 0
    @State private var showUnavailableHint = false
    @State private var unavailableHintHideToken = 0

    /// Grown-up mode: title moves OUT of the art into a caption below.
    private var captions: Bool { theme.mode == .grownup && showsCaption }

    private var showsResumeBar: Bool { (resumeFraction ?? 0) > 0 && !isDimmed }
    /// The token width, widened with the reader's type size on the opt-in
    /// path only (see `CardDynamicTypeWidth`); an explicit `width` wins.
    private var resolvedWidth: CGFloat {
        if let width { return width }
        guard usesDynamicTypeCaption else { return theme.posterWidth }
        return CardDynamicTypeWidth.width(token: theme.posterWidth, for: dynamicTypeSize)
    }

    public var body: some View {
        Button {
            if isDimmed {
                signalUnavailable(
                    shakes: $unavailableShakes,
                    hint: $showUnavailableHint,
                    hideToken: $unavailableHintHideToken
                )
            } else {
                onTap()
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    ItemImageView(
                        remoteURL: imageURL,
                        localURL: localImageURL,
                        seedText: item.seriesName ?? item.name,
                        aspect: Metrics.posterAspect,
                        blurHash: item.primaryBlurHash
                    )
                    .overlay {
                        if !captions {
                            // Lifted clear of the resume bar (6 pt + 12 pt inset).
                            CardScrim(title: item.name, sub: cardSubText(for: item),
                                      bPad: showsResumeBar ? 24 : 16)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if showsResumeBar, let resumeFraction {
                            KidProgressBar(fraction: resumeFraction, height: CardProgressMetrics.posterHeight)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 12)
                        }
                    }
                    .overlay {
                        if isDimmed { OfflineDimOverlay(showHint: showUnavailableHint) }
                    }
                    if let downloadPhase {
                        DownloadBadge(
                            phase: downloadPhase,
                            progress: downloadProgress,
                            size: 30,
                            usesGlassChrome: usesGlassChrome
                        )
                        .padding(9)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isWatched, !isDimmed {
                        WatchedBadge(size: 30, usesGlassChrome: usesGlassChrome)
                            .padding(9)
                    } else if isNew, !isDimmed {
                        NewBadge()
                            .padding(9)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.posterRadius, style: .continuous))
                .shadow(color: .black.opacity(theme.mode == .kid ? 0.30 : 0.34),
                        radius: theme.mode == .kid ? 5 : 14,
                        y: theme.mode == .kid ? 3 : 10)
                #if os(tvOS)
                .modifier(TVCardArtFocus())
                #endif

                if captions {
                    CardCaption(
                        title: item.name,
                        sub: cardCaptionSub(for: item),
                        usesDynamicTypeCaption: usesDynamicTypeCaption
                    )
                    #if os(tvOS)
                    // Clear of the art's focus lift.
                    .padding(.top, 16)
                    #endif
                }
            }
            .opacity(isDimmed ? 0.55 : 1)
        }
        // tvOS: the system focus lift is the focus indicator (see
        // `TVCardButtonStyle`). An inner style wins over a caller's
        // `.buttonStyle(.card)`, and CardPressStyle only scales on press, so
        // FinletTV cards showed no focus at all.
        #if os(tvOS)
        .modifier(TVCardButtonStyle())
        #else
        .buttonStyle(CardPressStyle(enabled: !isDimmed))
        #endif
        // iPad pointer: the card lifts under a trackpad/mouse cursor.
        .hoverLift()
        .modifier(ShakeEffect(travel: 5, animatableData: unavailableShakes))
        .markWatchedContextMenu(
            isWatched: isWatched,
            enabled: onToggleWatched != nil && !isDimmed,
            copy: theme.copy
        ) { onToggleWatched?($0) }
        .frame(width: resolvedWidth)
        .accessibilityLabel(item.name)
        .accessibilityValue(cardAccessibilityValue(
            // Speak what's shown: caption sub ("year · rating") when the
            // grown-up caption renders, scrim sub otherwise — same switch
            // TVPosterCard makes.
            subText: captions ? cardCaptionSub(for: item) : cardSubText(for: item),
            resumeFraction: resumeFraction,
            downloadPhase: downloadPhase,
            downloadProgress: downloadProgress,
            unavailable: isDimmed,
            watched: isWatched,
            isNew: isNew
        ))
        .accessibilityHint(isDimmed ? AppCopy.needsInternetHint : "")
        .accessibilityIdentifier("media-card")
    }
}

// MARK: - ThumbCard (16:9 landscape thumb with center play circle)

public struct ThumbCard: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public var item: MediaItem
    public var imageURL: URL?
    public var localImageURL: URL?
    public var resumeFraction: Double?
    public var downloadPhase: DownloadPhase?
    public var downloadProgress: Double
    public var isDimmed: Bool
    /// True → the top-leading watched check (`WatchedBadge`).
    public var isWatched: Bool
    /// True → the top-leading "NEW" capsule (`NewBadge`). Ignored while
    /// `isWatched` — the callers pass `store.showsNewBadge(item)`, which
    /// already excludes watched titles; this is the belt to that brace.
    public var isNew: Bool
    /// nil → the mode's token width (theme.thumbWidth).
    public var width: CGFloat?
    /// The center play symbol. On by default (every grown-up card keeps it);
    /// kid Home turns it off for cards whose tap opens Detail instead.
    public var showsPlayGlyph: Bool
    /// True → the tap starts playback, so VoiceOver says "Play <name>".
    public var playsOnTap: Bool
    /// True → the title sits under the art in every mode (kid too), leaving
    /// the art to the play glyph — for cards too short to hold both.
    public var captionBelow: Bool
    /// Opt-in path for Finlet's cards: semantic type, two lines, and a
    /// Dynamic Type bound instead of a hard font cap for the caption.
    public var usesDynamicTypeCaption: Bool
    /// nil follows the old Finlet opt-in path (`usesDynamicTypeCaption`) so
    /// existing callers keep their rendering unless they choose otherwise.
    public var usesGlassChrome: Bool
    public var onTap: () -> Void
    /// Non-nil turns the center play glyph into its own Play control.
    public var onPlay: (() -> Void)?
    /// Default true preserves the shipping app's current decorative glyph.
    public var showsPlayGlyphWithoutAction: Bool
    /// Non-nil → a "Mark watched/unwatched" context menu (iOS only); the
    /// Bool is the new watched state. Pass it only for grown-up PROFILES
    /// (`store.profileIsGrownUp`) — identity, not `theme.mode`.
    public var onToggleWatched: ((Bool) -> Void)?
    /// True on a screen that already names the show (a series page): the
    /// caption leads with the episode, "6. Stumpfest", not the series name.
    /// Default false keeps Continue Watching and every iOS caller.
    public var leadsWithEpisode: Bool

    public init(
        item: MediaItem,
        imageURL: URL? = nil,
        localImageURL: URL? = nil,
        resumeFraction: Double? = nil,
        downloadPhase: DownloadPhase? = nil,
        downloadProgress: Double = 0,
        isDimmed: Bool = false,
        isWatched: Bool = false,
        isNew: Bool = false,
        width: CGFloat? = nil,
        leadsWithEpisode: Bool = false,
        showsPlayGlyph: Bool = true,
        playsOnTap: Bool = false,
        captionBelow: Bool = false,
        usesDynamicTypeCaption: Bool = false,
        usesGlassChrome: Bool? = nil,
        onTap: @escaping () -> Void,
        onPlay: (() -> Void)? = nil,
        showsPlayGlyphWithoutAction: Bool = true,
        onToggleWatched: ((Bool) -> Void)? = nil
    ) {
        self.item = item
        self.imageURL = imageURL
        self.localImageURL = localImageURL
        self.resumeFraction = resumeFraction
        self.downloadPhase = downloadPhase
        self.downloadProgress = downloadProgress
        self.isDimmed = isDimmed
        self.isWatched = isWatched
        self.isNew = isNew
        self.width = width
        self.leadsWithEpisode = leadsWithEpisode
        self.showsPlayGlyph = showsPlayGlyph
        self.playsOnTap = playsOnTap
        self.captionBelow = captionBelow
        self.usesDynamicTypeCaption = usesDynamicTypeCaption
        self.usesGlassChrome = usesGlassChrome ?? usesDynamicTypeCaption
        self.onTap = onTap
        self.onPlay = onPlay
        self.showsPlayGlyphWithoutAction = showsPlayGlyphWithoutAction
        self.onToggleWatched = onToggleWatched
    }

    private var title: String {
        leadsWithEpisode ? cardEpisodeOwnTitle(for: item) : cardEpisodeTitle(for: item)
    }
    private var subText: String? {
        leadsWithEpisode ? cardEpisodeOwnSubText(for: item) : cardEpisodeSubText(for: item)
    }

    @State private var unavailableShakes: CGFloat = 0
    @State private var showUnavailableHint = false
    @State private var unavailableHintHideToken = 0

    private var captions: Bool { theme.mode == .grownup || captionBelow }

    private var showsResumeBar: Bool { (resumeFraction ?? 0) > 0 && !isDimmed }

    /// Same rule as PosterCard: the token width, widened at accessibility
    /// sizes on the opt-in path only; an explicit `width` wins.
    private var resolvedWidth: CGFloat {
        if let width { return width }
        guard usesDynamicTypeCaption else { return theme.thumbWidth }
        return CardDynamicTypeWidth.width(token: theme.thumbWidth, for: dynamicTypeSize)
    }

    /// The play circle draws glass on the opt-in path (and only where the
    /// OS can); otherwise the black-alpha disc with the white hairline.
    private var glassChrome: Bool { GlassCircleChrome.draws(usesGlassChrome) }
    private var showsCenterGlyph: Bool {
        isDimmed || onPlay != nil || (showsPlayGlyph && showsPlayGlyphWithoutAction)
    }

    public var body: some View {
        Button {
            if isDimmed {
                signalUnavailable(
                    shakes: $unavailableShakes,
                    hint: $showUnavailableHint,
                    hideToken: $unavailableHintHideToken
                )
            } else {
                onTap()
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    ItemImageView(
                        remoteURL: imageURL,
                        localURL: localImageURL,
                        seedText: item.seriesName ?? item.name,
                        aspect: Metrics.thumbAspect,
                        blurHash: item.thumbBlurHash
                    )
                    .overlay {
                        if !captions {
                            CardScrim(
                                title: title,
                                sub: subText,
                                titleSize: 16,
                                subSize: 11.5,
                                hPad: 12,
                                // Lifted clear of the resume bar (5 pt + 10 pt inset).
                                bPad: showsResumeBar ? 21 : 10
                            )
                        }
                    }
                    .overlay {
                        if showsCenterGlyph { centerGlyph }
                    }
                    .overlay(alignment: .bottom) {
                        if showsResumeBar, let resumeFraction {
                            KidProgressBar(fraction: resumeFraction, height: CardProgressMetrics.thumbHeight)
                                .padding(.horizontal, CardProgressMetrics.thumbInset)
                                .padding(.bottom, CardProgressMetrics.thumbInset)
                        }
                    }
                    if let downloadPhase {
                        DownloadBadge(
                            phase: downloadPhase,
                            progress: downloadProgress,
                            size: 30,
                            usesGlassChrome: usesGlassChrome
                        )
                        .padding(9)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isWatched, !isDimmed {
                        WatchedBadge(size: 30, usesGlassChrome: usesGlassChrome)
                            .padding(9)
                    } else if isNew, !isDimmed {
                        NewBadge()
                            .padding(9)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))
                .shadow(color: .black.opacity(theme.mode == .kid ? 0.28 : 0.32),
                        radius: theme.mode == .kid ? 5 : 13,
                        y: theme.mode == .kid ? 3 : 10)
                #if os(tvOS)
                .modifier(TVCardArtFocus())
                #endif

                if captions {
                    Group {
                        if theme.mode == .grownup || usesDynamicTypeCaption {
                            CardCaption(
                                title: title,
                                sub: subText,
                                usesDynamicTypeCaption: usesDynamicTypeCaption
                            )
                        } else {
                            CardCaption(title: title, sub: subText,
                                        titleSize: 17, subSize: 13, titleLines: 2)
                        }
                    }
                    #if os(tvOS)
                    // Clear of the art's focus lift.
                    .padding(.top, 12)
                    #endif
                }
            }
            .opacity(isDimmed ? 0.55 : 1)
        }
        // tvOS: the system focus lift is the focus indicator (see
        // `TVCardButtonStyle`). An inner style wins over a caller's
        // `.buttonStyle(.card)`, and CardPressStyle only scales on press, so
        // FinletTV cards showed no focus at all.
        #if os(tvOS)
        .modifier(TVCardButtonStyle())
        #else
        .buttonStyle(CardPressStyle(enabled: !isDimmed))
        #endif
        // iPad pointer: the card lifts under a trackpad/mouse cursor.
        .hoverLift()
        .modifier(ShakeEffect(travel: 5, animatableData: unavailableShakes))
        .markWatchedContextMenu(
            isWatched: isWatched,
            enabled: onToggleWatched != nil && !isDimmed,
            copy: theme.copy
        ) { onToggleWatched?($0) }
        .frame(width: resolvedWidth)
        .accessibilityLabel(playsOnTap ? "Play \(item.name)" : item.name)
        .accessibilityValue(cardAccessibilityValue(
            subText: subText,
            resumeFraction: resumeFraction,
            downloadPhase: downloadPhase,
            downloadProgress: downloadProgress,
            unavailable: isDimmed,
            watched: isWatched,
            isNew: isNew
        ))
        .accessibilityHint(isDimmed ? AppCopy.needsInternetHint : "")
        .accessibilityIdentifier("media-card")
    }

    @ViewBuilder private var centerGlyph: some View {
        VStack(spacing: 8) {
            if let onPlay, !isDimmed {
                Button(action: onPlay) {
                    playGlyph(systemName: "play.fill")
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel("Play \(item.name)")
            } else {
                playGlyph(systemName: isDimmed ? "wifi.slash" : "play.fill")
            }
            if showUnavailableHint {
                UnavailableHintBubble()
            }
        }
    }

    private func playGlyph(systemName: String) -> some View {
        ZStack {
            if !glassChrome {
                Circle()
                    .fill(Color.black.opacity(0.4))
                Circle()
                    .strokeBorder(Color.white.opacity(0.7), lineWidth: 2)
            }
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(glassChrome ? nil : .white)
        }
        .frame(width: 48, height: 48)
        .modifier(GlassCircleChrome(enabled: glassChrome))
    }
}

// MARK: - PersonTile (cast & crew strip — grown-up detail screens)

/// One cast/crew member: round headshot (initial when the server has no
/// image), name, and role label. Display-only in v1 — deliberately not a
/// button (person → filmography navigation is out of scope this pass).
struct PersonTile: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var person: PersonInfo
    var imageURL: URL?
    /// Headshot diameter (TV passes a bigger one).
    var size: CGFloat = 84
    var nameSize: CGFloat = 14
    var roleSize: CGFloat = 12.5
    var usesDynamicTypeCaption: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(theme.surface)
                Text(String(person.name.prefix(1)))
                    .font(theme.display(size * 0.4, weight: .semibold))
                    .foregroundColor(theme.dim)
                if let imageURL {
                    ItemImageView(
                        remoteURL: imageURL,
                        localURL: nil,
                        seedText: person.name,
                        aspect: 1
                    )
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                }
            }
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(theme.hairline, lineWidth: 1))

            if usesDynamicTypeCaption {
                Text(person.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            } else {
                Text(person.name)
                    .font(theme.body(nameSize, weight: .semibold, cap: AppFont.cardMaxScale))
                    .foregroundColor(theme.text)
                    .lineLimit(1)
            }
            if let role = person.roleLabel {
                if usesDynamicTypeCaption {
                    Text(role)
                        .font(.caption.weight(.medium))
                        .foregroundColor(theme.dim)
                        .lineLimit(2)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                } else {
                    Text(role)
                        .font(theme.body(roleSize, weight: .medium, cap: AppFont.cardMaxScale))
                        .foregroundColor(theme.dim)
                        .lineLimit(1)
                }
            }
        }
        // The opt-in tile widens with its bounded two-line name the same
        // way the cards do — a 110pt column fits seven characters of a
        // 25pt name per line, which breaks most surnames mid-word.
        .frame(width: usesDynamicTypeCaption
            ? CardDynamicTypeWidth.width(token: max(size + 26, 110), for: dynamicTypeSize)
            : max(size + 26, 110))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(person.roleLabel.map { "\(person.name), \($0)" } ?? person.name)
    }
}

// MARK: - MediaRow (horizontal row with big kid-friendly paging arrows)

public struct MediaRow<Content: View>: View {
    @Environment(\.theme) private var theme

    public var title: String
    public var items: [MediaItem]
    /// nil → the mode's token poster width; pass theme.thumbWidth for thumb
    /// rows.
    public var cardWidth: CGFloat?
    public var accent: Color?
    private let content: (MediaItem) -> Content

    @State private var rowWidth: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0

    public init(
        title: String,
        items: [MediaItem],
        cardWidth: CGFloat? = nil,
        accent: Color? = nil,
        @ViewBuilder content: @escaping (MediaItem) -> Content
    ) {
        self.title = title
        self.items = items
        self.cardWidth = cardWidth
        self.accent = accent
        self.content = content
    }

    private var resolvedCardWidth: CGFloat { cardWidth ?? theme.posterWidth }

    private var contentWidth: CGFloat {
        guard !items.isEmpty else { return 0 }
        return CGFloat(items.count) * resolvedCardWidth
            + CGFloat(items.count - 1) * Metrics.rowGap
            + Metrics.contentPadding * 2
    }

    private var canScrollLeft: Bool { scrollOffset < -8 }
    private var canScrollRight: Bool { contentWidth + scrollOffset > rowWidth + 8 }

    public var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                rowTitle
                    .padding(.horizontal, Metrics.contentPadding)

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: Metrics.rowGap) {
                            ForEach(items) { item in
                                content(item).id(item.id)
                            }
                        }
                        .padding(.horizontal, Metrics.contentPadding)
                        .padding(.top, 6)
                        .padding(.bottom, 14)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: RowScrollOffsetKey.self,
                                    value: geo.frame(in: .named("mediaRow")).minX
                                )
                            }
                        )
                    }
                    .coordinateSpace(name: "mediaRow")
                    .onPreferenceChange(RowScrollOffsetKey.self) { scrollOffset = $0 }
                    .overlay(alignment: .leading) {
                        if canScrollLeft {
                            RowArrowButton(direction: -1) { nudge(-1, proxy: proxy) }
                                .padding(.leading, 8)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if canScrollRight {
                            RowArrowButton(direction: 1) { nudge(1, proxy: proxy) }
                                .padding(.trailing, 8)
                        }
                    }
                }
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { rowWidth = geo.size.width }
                            .onChange(of: geo.size.width) { rowWidth = $0 }
                    }
                )
            }
            .padding(.bottom, 16)
        }
    }

    /// Kid: display type + accent tick. Grown-up: uppercase letter-spaced
    /// dim label — the mode-branched row-title anatomy PhoneCards/TVCards
    /// already had.
    @ViewBuilder private var rowTitle: some View {
        if theme.mode == .kid {
            HStack(spacing: 10) {
                SectionTick(color: accent ?? theme.accent)
                Text(title)
                    .font(theme.display(25, weight: .semibold))
                    .foregroundColor(theme.text)
            }
        } else {
            Text(title.uppercased())
                .font(theme.body(15, weight: .semibold))
                .tracking(1.6)
                .foregroundColor(theme.dim)
        }
    }

    /// Scroll by roughly one visible page of cards.
    private func nudge(_ direction: Int, proxy: ScrollViewProxy) {
        // Named distinctly from the `cardWidth` property it resolves.
        let stepWidth = resolvedCardWidth
        let step = stepWidth + Metrics.rowGap
        let visible = max(rowWidth - Metrics.contentPadding * 2, stepWidth)
        let perPage = max(1, Int((visible + Metrics.rowGap) / step))
        let current = Int(round(max(0, -scrollOffset) / step))
        let target = max(0, min(items.count - 1, current + direction * perPage))
        withAnimation(.easeInOut(duration: 0.35)) {
            proxy.scrollTo(items[target].id, anchor: UnitPoint(x: 0, y: 0.5))
        }
    }
}

private struct RowScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Big tappable "more this way" arrow (kid pass: ≥44pt target).
private struct RowArrowButton: View {
    @Environment(\.theme) private var theme
    var direction: Int
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(theme.surface.opacity(0.95))
                Circle()
                    .strokeBorder(theme.hairline, lineWidth: 1)
                Image(systemName: direction > 0 ? "chevron.right" : "chevron.left")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(theme.text)
            }
            .frame(width: 56, height: 56)
            .shadow(color: .black.opacity(0.45), radius: 11, y: 8)
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel(direction > 0 ? "Scroll right for more" : "Scroll left")
    }
}

// MARK: - Preview fixtures (shared across component previews)

enum PreviewFixtures {
    static let movie = MediaItem(
        id: "m1",
        name: "The Sleepy Dragon",
        type: .movie,
        overview: "A small dragon who can't stay awake saves nap time for everyone.",
        tags: ["Bedtime", "Animals"],
        officialRating: "TV-Y",
        runTimeTicks: 52 * 60 * JellyfinTicks.perSecond
    )

    static let series = MediaItem(
        id: "s1",
        name: "Ocean Explorers",
        type: .series,
        officialRating: "TV-Y7",
        recursiveItemCount: 8
    )

    static let episode = MediaItem(
        id: "e1",
        name: "The Coral Castle",
        type: .episode,
        runTimeTicks: 22 * 60 * JellyfinTicks.perSecond,
        seriesId: "s1",
        seriesName: "Ocean Explorers",
        indexNumber: 3
    )

    static let homeVideo = MediaItem(
        id: "v1",
        name: "Beach Day 2024",
        type: .video,
        runTimeTicks: 14 * 60 * JellyfinTicks.perSecond
    )

    static let rowItems: [MediaItem] = [
        movie, series,
        MediaItem(id: "m2", name: "Robot Pals", type: .movie, runTimeTicks: 48 * 60 * JellyfinTicks.perSecond),
        MediaItem(id: "m3", name: "Space Picnic", type: .movie, runTimeTicks: 61 * 60 * JellyfinTicks.perSecond),
        MediaItem(id: "m4", name: "Dino Marching Band", type: .movie, runTimeTicks: 44 * 60 * JellyfinTicks.perSecond),
        MediaItem(id: "m5", name: "The Littlest Cloud", type: .movie, runTimeTicks: 39 * 60 * JellyfinTicks.perSecond),
        MediaItem(id: "m6", name: "Snail Mail", type: .movie, runTimeTicks: 47 * 60 * JellyfinTicks.perSecond),
        MediaItem(id: "m7", name: "Moon Garden", type: .movie, runTimeTicks: 55 * 60 * JellyfinTicks.perSecond),
    ]
}

// MARK: - Previews

struct Cards_Previews: PreviewProvider {
    static var previews: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 18) {
                    PosterCard(item: PreviewFixtures.movie, resumeFraction: 0.45, downloadPhase: .done, onTap: {})
                    PosterCard(item: PreviewFixtures.series, downloadPhase: .downloading, downloadProgress: 0.6, onTap: {})
                    PosterCard(item: PreviewFixtures.movie, isDimmed: true, onTap: {})
                    ThumbCard(item: PreviewFixtures.episode, resumeFraction: 0.3, onTap: {})
                    ThumbCard(item: PreviewFixtures.homeVideo, downloadPhase: .done, onTap: {})
                }
                .padding(.horizontal, Metrics.contentPadding)

                // The fork's path: glass badges and play circle.
                HStack(alignment: .top, spacing: 18) {
                    PosterCard(item: PreviewFixtures.movie, isWatched: true, usesDynamicTypeCaption: true, onTap: {})
                    PosterCard(item: PreviewFixtures.series, downloadPhase: .downloading, downloadProgress: 0.6, usesDynamicTypeCaption: true, onTap: {})
                    ThumbCard(item: PreviewFixtures.episode, downloadPhase: .queued, usesDynamicTypeCaption: true, onTap: {})
                }
                .padding(.horizontal, Metrics.contentPadding)

                MediaRow(title: "Movies", items: PreviewFixtures.rowItems) { item in
                    PosterCard(item: item, onTap: {})
                }
            }
            .padding(.vertical, 30)
        }
        .background(AppTheme.playful.bg)
        .environment(\.theme, .playful)
        .previewInterfaceOrientation(.landscapeLeft)
    }
}
