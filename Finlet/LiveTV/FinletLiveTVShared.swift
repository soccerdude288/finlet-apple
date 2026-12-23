import SwiftUI
import UIKit

// MARK: - Live TV pieces shared by Finlet (iOS/iPadOS) and FinletTV
//
// Formatting, the channel logo, the Live/New badge, channel stepping, and
// the view VLCKit draws into. Everything here is platform-neutral; sizes
// come from the caller.

enum FinletLiveTVFormat {
    static func timeRange(_ program: LiveTVProgram) -> String {
        let start = program.start.formatted(date: .omitted, time: .shortened)
        let end = program.end.formatted(date: .omitted, time: .shortened)
        return "\(start) – \(end)"
    }

    static func remaining(_ program: LiveTVProgram, now: Date) -> String {
        let minutes = max(1, Int(program.end.timeIntervalSince(now) / 60))
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min left" : "\(minutes) min left"
    }

    static func day(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide))
    }

    /// "4.1  KTVX" — number and name, either may be missing.
    static func channelLine(_ channel: LiveTVChannel) -> String {
        [channel.number, channel.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    /// "Today 8:00 – 9:00 PM · 60 min · 4.1 KTVX"
    static func whenLine(_ program: LiveTVProgram, channel: LiveTVChannel, now: Date) -> String {
        let channelText = [channel.number, channel.name].compactMap { $0 }.joined(separator: " ")
        let minutes = Int(program.duration / 60)
        return "\(day(program.start, now: now)) \(timeRange(program)) · \(minutes) min · \(channelText)"
    }
}

// MARK: - Channel stepping

enum FinletLiveTVChannelStep {
    /// The channel `delta` places from `current` in guide order, wrapping at
    /// either end like a cable box. Nil when there is nowhere to go.
    static func channel(
        from currentID: String?,
        delta: Int,
        in channels: [LiveTVChannel]
    ) -> LiveTVChannel? {
        guard !channels.isEmpty, delta != 0 else { return nil }
        guard let currentID, let index = channels.firstIndex(where: { $0.id == currentID }) else {
            return channels.first
        }
        let count = channels.count
        let next = ((index + delta) % count + count) % count
        return next == index ? nil : channels[next]
    }
}

// MARK: - Channel logo

struct FinletLiveTVLogo: View {
    @EnvironmentObject private var store: AppStore
    let channel: LiveTVChannel
    let size: CGSize
    @State private var image: UIImage?
    @Environment(\.displayScale) private var displayScale

    private var url: URL? {
        (store.api as? LiveTVAPI)?
            .liveTVImageURL(itemID: channel.id, tag: channel.imageTag, maxWidth: Int(size.width * displayScale))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Text(channel.number ?? String(channel.name.prefix(4)))
                    .font(.system(size: size.height * 0.32, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await ImageLoader.shared.image(from: url)
        }
    }
}

/// A programme's own artwork, if the guide has any.
struct FinletLiveTVProgramImage: View {
    @EnvironmentObject private var store: AppStore
    let program: LiveTVProgram
    let maxWidth: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: program.id) {
            guard let url = (store.api as? LiveTVAPI)?
                .liveTVImageURL(itemID: program.id, tag: program.imageTag, maxWidth: maxWidth)
            else { image = nil; return }
            image = await ImageLoader.shared.image(from: url)
        }
    }

    /// Whether there is anything to load at all.
    static func hasImage(_ program: LiveTVProgram) -> Bool {
        !(program.imageTag ?? "").isEmpty
    }
}

// MARK: - Badge

struct FinletLiveTVBadge: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(text == "Live" ? Color.red : Color.accentColor, in: Capsule())
            .foregroundStyle(.white)
    }
}

// MARK: - Video surface

/// Hosts the view VLCKit draws into. The playback object owns the view (so
/// a channel change never tears the surface down); this only places it.
struct FinletLiveTVVideoSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if view.superview !== container { attach(to: container) }
    }

    private func attach(to container: UIView) {
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
    }
}
