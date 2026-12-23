import SwiftUI

// MARK: - QuickConnectPanel (code sign-in surface, iOS/iPadOS)
// Hosted inside the manual sign-in panels: starts an attempt on appear,
// shows the big code while the store polls, and surfaces timeout/failure
// with a retry. The store owns the state machine — an approved code enters
// the session through the normal `enterSession` path (kid-safety: same PIN
// setup offer as any other grown-up sign-in), which dismisses the host.

struct QuickConnectPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var onCancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(theme.copy.quickConnectTitle)
                .font(theme.display(20, weight: .semibold))
                .foregroundColor(theme.text)

            switch store.quickConnectPhase {
            case .idle, .starting:
                ProgressView()
                    .tint(theme.accent)
                    .padding(.vertical, 12)

            case .waitingForApproval(let code):
                Text(theme.copy.quickConnectInstruction)
                    .font(theme.body(14, weight: .bold))
                    .foregroundColor(theme.dim)
                    .multilineTextAlignment(.center)

                Text(Self.spaced(code))
                    .font(.system(size: 40, weight: .heavy, design: .monospaced))
                    .foregroundColor(theme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .accessibilityLabel(theme.copy.quickConnectCodeReady(code))
                    .accessibilityIdentifier("quickconnect-code")

                HStack(spacing: 10) {
                    ProgressView()
                        .tint(theme.dim)
                    Text(theme.copy.quickConnectWaiting)
                        .font(theme.body(13, weight: .bold))
                        .foregroundColor(theme.dim)
                }

            case .failed(let message):
                Text(message)
                    .font(theme.body(14, weight: .bold))
                    .foregroundColor(Palette.alert)
                    .multilineTextAlignment(.center)

                Button {
                    store.beginQuickConnect()
                } label: {
                    Text(theme.copy.quickConnectRetry)
                        .font(theme.display(16, weight: .semibold))
                        .foregroundColor(theme.bg)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(theme.accent))
                }
                .accessibilityIdentifier("quickconnect-retry")
            }

            if let onCancel {
                Button {
                    store.cancelQuickConnect()
                    onCancel()
                } label: {
                    Text(theme.copy.cancel)
                        .font(theme.display(15, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 16)
                }
                .accessibilityIdentifier("quickconnect-cancel")
            }
        }
        .onAppear { store.beginQuickConnect() }
        .onDisappear { store.cancelQuickConnect() }
    }

    /// "ABC123" → "A B C 1 2 3" so the code reads at a glance across a room.
    static func spaced(_ code: String) -> String {
        code.map(String.init).joined(separator: " ")
    }
}
