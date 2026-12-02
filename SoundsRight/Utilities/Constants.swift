import Foundation

enum TTSVoice: String, CaseIterable, Identifiable {
    case avaNeural = "en-US-AvaNeural"
    case emmaMultilingualNeural = "en-US-EmmaMultilingualNeural"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .avaNeural:
            return "Ava"
        case .emmaMultilingualNeural:
            return "Emma"
        }
    }

    /// True for voices that auto-detect the input language instead of always
    /// speaking en-US. The Edge readaloud endpoint rejects the `<lang>` SSML
    /// element that would pin the language, so detection cannot be overridden.
    var isMultilingual: Bool {
        switch self {
        case .avaNeural:
            return false
        case .emmaMultilingualNeural:
            return true
        }
    }

    /// Shown under the voice picker in Settings.
    var pronunciationNote: String {
        switch self {
        case .avaNeural:
            return "American English only — single words always get the American pronunciation."
        case .emmaMultilingualNeural:
            return "Multilingual — guesses the language from the text, so an isolated word (e.g. “lap”) may be read as another language."
        }
    }
}

enum PlaybackRate: Double, CaseIterable, Comparable, Identifiable {
    case slow = 0.5
    case moderate = 0.75
    case normal = 1.0
    case fast = 1.25
    case faster = 1.5

    static let defaultOptions: [PlaybackRate] = [.slow, .moderate, .normal, .fast, .faster]

    var id: Double { rawValue }

    var ssmlRate: String {
        let percentage = Int(((rawValue - 1.0) * 100).rounded())
        return percentage >= 0 ? "+\(percentage)%" : "\(percentage)%"
    }

    var displayLabel: String {
        switch self {
        case .slow:
            return "0.5x"
        case .moderate:
            return "0.75x"
        case .normal:
            return "1.0x"
        case .fast:
            return "1.25x"
        case .faster:
            return "1.5x"
        }
    }

    static func < (lhs: PlaybackRate, rhs: PlaybackRate) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    static func options(from rawValue: String) -> [PlaybackRate] {
        let parsedRates = rawValue
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .compactMap(PlaybackRate.init(rawValue:))

        return sanitized(parsedRates)
    }

    static func storageValue(for rates: [PlaybackRate]) -> String {
        sanitized(rates)
            .map { String($0.rawValue) }
            .joined(separator: ",")
    }

    static func sanitized(_ rates: [PlaybackRate]) -> [PlaybackRate] {
        let uniqueRates = Array(Set(rates)).sorted()
        return uniqueRates.isEmpty ? defaultOptions : uniqueRates
    }
}

enum ActivationMode: String, CaseIterable {
    case translation = "translation"
    case soundOnly = "soundOnly"

    var displayName: String {
        switch self {
        case .translation: return "Translation"
        case .soundOnly: return "Sound Only"
        }
    }
}

/// How lookups are initiated: the global keyboard shortcuts only (default), or
/// additionally by selecting text with the mouse and letting the pointer rest.
enum ActivationTrigger: String, CaseIterable, Identifiable {
    case shortcut = "shortcut"
    case hover = "hover"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .shortcut: return "Keyboard Shortcut"
        case .hover: return "Hover"
        }
    }

    /// Shown under the trigger picker in Settings.
    var settingsNote: String {
        switch self {
        case .shortcut:
            return "Lookups start when you press one of the shortcuts above."
        case .hover:
            return "Select text with the mouse, then rest the pointer for a moment to translate and speak it. The shortcuts keep working too."
        }
    }
}

/// Who initiated an activation. Hover triggers fire speculatively (any mouse
/// selection arms them), so their failures stay quiet instead of toasting.
enum ActivationSource {
    case userInitiated
    case hover
}

enum AppConstants {
    static let dictionaryAPIBaseURL = "https://api.dictionaryapi.dev/api/v2/entries/en/"
    /// The host Edge 155+ Read Aloud synthesizes through. The legacy
    /// `speech.platform.bing.com/.../readaloud/edge/v1` host answers the
    /// WebSocket upgrade with 403 since October 2026 (rany2/edge-tts#490);
    /// this one still accepts the v1 `Sec-MS-GEC` token.
    static let edgeTTSEndpoint = "wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1"
    /// Idle timeout between WebSocket frames during Edge TTS synthesis.
    static let edgeTTSIdleTimeout: TimeInterval = 10
    /// Hard ceiling on a whole Edge TTS synthesis, even if the server keeps trickling frames.
    static let edgeTTSSynthesisDeadline: TimeInterval = 30
    static let maxInputLength = 1000
    /// How long to wait for the synthesized Cmd+C to land on the pasteboard.
    static let pasteboardCopyTimeoutNanoseconds: UInt64 = 500_000_000
    static let audioCacheMaxEntries = 20
    /// Size cap for the on-disk audio cache (Application Support/SoundsRight/AudioCache).
    static let audioCacheDiskMaxBytes = 50 * 1024 * 1024
    static let defaultVoice = TTSVoice.avaNeural
    /// Entry cap for the in-memory translation and dictionary result caches.
    static let lookupCacheMaxEntries = 200
    /// How many automatic history entries to keep (menu bar → Recent).
    static let recentLookupsMaxEntries = 20
    /// How many recent lookups the menu bar dropdown shows.
    static let recentLookupsMenuLimit = 4
    /// How long a transient toast stays on screen before fading out.
    static let toastDisplayDuration: TimeInterval = 1.6
    /// Hover trigger: minimum mouse-drag distance (pt) for a mouse-up to be
    /// treated as a text-selection drag rather than a plain click.
    static let hoverSelectionDragThreshold: CGFloat = 6
    /// Hover trigger: how long the pointer must rest before the lookup fires.
    static let hoverDwellSeconds: TimeInterval = 0.7
    /// Hover trigger: pointer drift (pt) still counted as "resting" while the
    /// dwell timer runs.
    static let hoverPointerTolerance: CGFloat = 8
    /// Hover trigger: how long after a selection gesture a pointer rest can
    /// still fire the lookup before the gesture expires.
    static let hoverArmWindowSeconds: TimeInterval = 4
    /// Hover trigger: how often the pointer is sampled while a gesture is armed.
    static let hoverPollIntervalNanoseconds: UInt64 = 100_000_000
    /// Distributed notification tccd posts when the accessibility trust table
    /// changes — the live signal that the user just granted/revoked access.
    static let accessibilityTrustChangedNotification = "com.apple.accessibility.api"

    // MARK: - Dictation

    /// Capture rate for dictation. Whisper's feature extractor expects exactly
    /// 16 kHz, and both Apple engines accept it, so nothing resamples twice.
    static let dictationSampleRate: Double = 16_000
    /// Clips shorter than this are treated as a misfire rather than speech.
    static let dictationMinDuration: TimeInterval = 0.4
    /// Hard ceiling on one dictation, so a forgotten toggle can't record forever.
    static let dictationMaxDuration: TimeInterval = 180
    /// How much capture buffer is reserved when recording starts. Covers a
    /// normal dictation outright so the real-time tap never has to grow the
    /// buffer, without reserving the full three-minute ceiling (11 MB) for a
    /// clip that is usually a few seconds long.
    static let dictationCaptureReserveDuration: TimeInterval = 20
    /// Extra audio kept after the stop request, so the last syllable — released
    /// together with the hotkey — is not clipped.
    static let dictationStopTailDuration: TimeInterval = 0.25
    /// How many times one recording rebuilds its audio engine after the input
    /// hardware changes format. A Bluetooth headset does this once per
    /// recording (A2DP → hands-free when its microphone opens); a device that
    /// keeps flapping past this is reported as a failure instead of looping.
    static let dictationMaxEngineRestarts = 3
    /// A recording that ran at least this long without the microphone
    /// delivering a single buffer is reported as dead input, not as "too
    /// short". Generous because a Bluetooth headset can take most of a second
    /// to bring its hands-free audio link up.
    static let dictationNoAudioTimeout: TimeInterval = 1.5
    /// Peak amplitude below which a clip counts as silence. Whisper hallucinates
    /// fluent sentences out of room tone, so these never reach the model.
    static let dictationSilencePeakThreshold: Float = 0.012
    /// Press-and-hold longer than this is push-to-talk (release stops). A quicker
    /// tap latches recording on until the shortcut is pressed a second time.
    static let dictationHoldThreshold: TimeInterval = 0.35
    /// How often the HUD's level meter and elapsed timer refresh.
    static let dictationMeterIntervalNanoseconds: UInt64 = 50_000_000
    /// Default Core ML Whisper build.
    static let defaultWhisperModel = WhisperModelVariant.largeV3TurboCompressed
    /// Hugging Face repository the Core ML Whisper builds come from.
    static let whisperModelRepository = "argmaxinc/whisperkit-coreml"
    /// Minimum lead the winning language needs before a two-way detection is
    /// trusted; below it we keep the previous language instead of flip-flopping.
    static let dictationLanguageConfidenceMargin: Float = 0.10
    /// How long the transcribed text stays on the pasteboard before the user's
    /// previous clipboard is restored. Electron and browser targets service a
    /// synthesized ⌘V well after the event is posted.
    static let dictationClipboardRestoreDelay: TimeInterval = 1.5
    /// Transcripts kept in memory (menu bar → Recent Dictations), so a paste
    /// that landed nowhere can still be recovered.
    static let recentDictationsMaxEntries = 3
}
