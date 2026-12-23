#if os(iOS) && canImport(Speech)
import SwiftUI
import Speech
import AVFoundation

// MARK: - Voice search (iOS only)
// A mic button on the search fields feeding on-device speech recognition
// into the existing debounced search. tvOS is untouched (the system
// keyboard has dictation). Availability follows the pure
// `VoiceSearchAvailability` rule: denied permission, no recognizer, or no
// ON-DEVICE recognition support (a kid's voice never leaves the device — no
// server fallback) hides the button. SearchScreen shows a kid-friendly
// alternative when that happens.

@MainActor
final class VoiceSearchController: NSObject, ObservableObject {
    enum Issue: Equatable {
        case denied, unsupported, retry
    }
    /// Partial results stream here; the screens mirror it into their query
    /// state, and the existing 300 ms debounce does the rest.
    @Published private(set) var transcript = ""
    @Published private(set) var isListening = false
    /// Whether the mic button renders at all (see VoiceSearchAvailability).
    @Published private(set) var visible: Bool
    @Published private(set) var issue: Issue?
    @Published private(set) var isStarting = false

    private let recognizer = SFSpeechRecognizer()
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0

    override init() {
        visible = VoiceSearchAvailability.buttonVisible(
            speech: Self.speechPermission,
            microphone: Self.microphonePermission,
            recognizerAvailable: recognizer != nil,
            supportsOnDeviceRecognition: recognizer?.supportsOnDeviceRecognition ?? false
        )
        issue = Self.currentIssue(recognizer: recognizer)
        super.init()
    }

    private static func currentIssue(recognizer: SFSpeechRecognizer?) -> Issue? {
        if speechPermission == .denied || microphonePermission == .denied { return .denied }
        if recognizer == nil || recognizer?.supportsOnDeviceRecognition != true { return .unsupported }
        return nil
    }

    static var speechPermission: VoiceSearchAvailability.Permission {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        default: return .notDetermined
        }
    }

    static var microphonePermission: VoiceSearchAvailability.Permission {
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    func refreshAvailability() {
        visible = VoiceSearchAvailability.buttonVisible(
            speech: Self.speechPermission,
            microphone: Self.microphonePermission,
            recognizerAvailable: recognizer != nil,
            supportsOnDeviceRecognition: recognizer?.supportsOnDeviceRecognition ?? false
        )
        if let current = Self.currentIssue(recognizer: recognizer) { issue = current }
        else if issue != .retry { issue = nil }
    }

    func toggle() {
        guard !isStarting else { return }
        if isListening {
            stop()
        } else {
            Task { await start() }
        }
    }

    /// Ask only for undecided permissions. Once denied, retries never prompt.
    func start() async {
        guard !isStarting else { return }
        refreshAvailability()
        guard visible else { return }
        isStarting = true
        defer { isStarting = false }
        let attempt = generation
        if Self.speechPermission == .notDetermined {
            _ = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
        }
        refreshAvailability()
        guard generation == attempt else { return }
        guard Self.speechPermission == .granted else {
            return
        }
        if Self.microphonePermission == .notDetermined {
            _ = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
        refreshAvailability()
        guard generation == attempt else { return }
        guard Self.microphonePermission == .granted else { return }
        beginRecognition()
    }

    private func beginRecognition() {
        guard let recognizer, recognizer.isAvailable else {
            issue = .retry
            return
        }
        stop()
        transcript = ""

        // A transient capture session while listening; deactivated (with
        // notify) on stop so it never lingers into the player's .playback
        // session. `.playAndRecord` — NOT `.record` —
        // because `.duckOthers` is only valid with the play-capable
        // categories; `.record` + `.duckOthers` throws every time, leaving
        // the previous category live and the input node in whatever state
        // that implies. A thrown setCategory is handled explicitly: no
        // capture is attempted (the tap is a quiet no-op and the failure is
        // logged) — never a crash.
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            #if DEBUG
            print("VoiceSearch: audio session setup failed: \(error)")
            #endif
            issue = .retry
            return
        }

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // On-device ONLY: the button is hidden when the recognizer can't do
        // on-device recognition (see VoiceSearchAvailability), so this flag
        // is a hard guarantee — a kid's voice never leaves the device.
        request.requiresOnDeviceRecognition = true

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // A 0 Hz input format (no usable route — e.g. the session grab
        // failed upstream, or a broken route change) would make installTap
        // raise an NSException, which Swift cannot catch. Bail out instead.
        guard format.sampleRate > 0 else {
            stopAudio()
            issue = .retry
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            stopAudio()
            issue = .retry
            return
        }
        audioEngine = engine
        self.request = request
        isListening = true
        issue = nil
        let capture = generation

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.generation == capture else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal { self.stop() }
                }
                if error != nil, self.isListening {
                    self.stop()
                    self.refreshAvailability()
                    if self.visible { self.issue = .retry }
                }
            }
        }
    }

    func stop() {
        generation += 1
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        stopAudio()
        if isListening {
            isListening = false
        }
    }

    private func stopAudio() {
        if let audioEngine {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation
        )
    }
}

// MARK: - Mic button

/// The search-field mic affordance. Hidden entirely when voice search can't
/// work (denied permission / no on-device recognition) — never a dead
/// button. While something is PLAYING the button stays visible but dimmed,
/// and a tap explains instead of starting capture: reconfiguring the audio
/// session for the mic would rip the sound away from the show (the pure
/// `VoiceSearchAvailability.captureAllowed` rule — simplest correct rule,
/// no category save/restore dance around the player's session).
struct VoiceSearchMicButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var voice: VoiceSearchController
    var identifier: String
    var size: CGFloat = 16
    /// True while the app's player is up — capture must not start.
    var playbackActive: Bool = false

    /// Dynamic Type scaling for the icon.
    @ScaledMetric(relativeTo: .body) private var iconScale: CGFloat = 1
    @State private var showPlaybackHint = false
    @State private var playbackHintHideToken = 0

    var body: some View {
        if voice.visible {
            Button {
                if !VoiceSearchAvailability.captureAllowed(playbackActive: playbackActive) {
                    // Say why instead of a dead tap (bubble + VoiceOver).
                    let line = theme.copy.voiceSearchDuringPlayback
                    Announce.post(line)
                    withAnimation(.easeOut(duration: 0.18)) { showPlaybackHint = true }
                    playbackHintHideToken += 1
                    let token = playbackHintHideToken
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        guard token == playbackHintHideToken else { return }
                        withAnimation(.easeIn(duration: 0.18)) { showPlaybackHint = false }
                    }
                } else {
                    voice.toggle()
                }
            } label: {
                Image(systemName: voice.isListening ? "mic.fill" : "mic")
                    .font(.system(size: size * iconScale, weight: .semibold))
                    .foregroundColor(voice.isListening ? theme.accent : theme.dim)
                    .opacity(playbackActive ? 0.4 : 1)
                    // Visual icon stays compact; the tap target is ≥44pt.
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .overlay(alignment: .top) {
                if showPlaybackHint {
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
            .accessibilityHint(playbackActive ? theme.copy.voiceSearchDuringPlayback : "")
            .accessibilityIdentifier(identifier)
        }
    }
}
#endif
