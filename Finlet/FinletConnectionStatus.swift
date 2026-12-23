import SwiftUI

// MARK: - FinletConnectionStatus
// What the app should SAY about its connection, in one pure place.
//
// `AppStore.offline` is one boolean for two different problems with two
// different fixes: the device has no network (nothing to try), or the device
// is online and the server is not answering (try again, or add an address).
// Screens used to show a quiet line on Home only; this is the vocabulary the
// shell banner, the profile picker and Settings all share.

enum FinletConnectionStatus: Equatable {
    /// Reachable, or nothing configured yet (setup owns that screen).
    case online
    /// A recheck is running and the answer is not in yet.
    case checking
    /// The OS reports no network at all.
    case noNetwork
    /// The OS has a network but no saved address answers.
    case serverUnreachable

    static func resolve(
        hasServer: Bool,
        networkAvailable: Bool,
        hasReachableAddress: Bool,
        checking: Bool
    ) -> Self {
        guard hasServer else { return .online }
        if networkAvailable && hasReachableAddress { return .online }
        if checking { return .checking }
        return networkAvailable ? .serverUnreachable : .noNetwork
    }

    var isOffline: Bool { self != .online }

    /// A retry makes sense only when the device itself can reach the
    /// network; "No internet" has nothing to try.
    var canRetry: Bool { self == .serverUnreachable }

    func title(serverName: String?) -> String {
        switch self {
        case .online: return "Connected"
        case .checking: return "Checking connection…"
        case .noNetwork: return "No internet connection"
        case .serverUnreachable:
            if let serverName, !serverName.isEmpty { return "Can't reach \(serverName)" }
            return "Can't reach your server"
        }
    }

    var detail: String {
        switch self {
        case .online: return ""
        case .checking: return "Looking for your server."
        case .noNetwork: return "Showing what's downloaded."
        case .serverUnreachable: return "Showing downloads. Still trying."
        }
    }

    var symbol: String {
        switch self {
        case .online: return "checkmark.circle"
        case .checking: return "arrow.triangle.2.circlepath"
        case .noNetwork: return "wifi.slash"
        case .serverUnreachable: return "server.rack"
        }
    }
}

extension AppStore {
    /// The store's connection state in the banner's vocabulary.
    var finletConnectionStatus: FinletConnectionStatus {
        .resolve(
            hasServer: activeServer != nil,
            networkAvailable: networkAvailable,
            hasReachableAddress: effectiveAddress != nil,
            checking: isCheckingConnection
        )
    }
}

// MARK: - FinletConnectionBanner

/// A glass capsule that appears at the top of every tab while offline and
/// leaves when the server answers. Hidden entirely when online, so a healthy
/// session pays nothing for it.
struct FinletConnectionBanner: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let status = store.finletConnectionStatus
        Group {
            if status.isOffline {
                content(status)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: status)
    }

    private func content(_ status: FinletConnectionStatus) -> some View {
        let layout: AnyLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if status == .checking {
                ProgressView()
            } else {
                Image(systemName: status.symbol)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(status.title(serverName: store.activeServer?.name))
                    .font(.subheadline.weight(.semibold))
                Text(status.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 4) }
            if status.canRetry {
                Button("Try Again") {
                    Task { await store.recheckConnection() }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityIdentifier("connection-banner-retry")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("connection-banner")
    }
}
