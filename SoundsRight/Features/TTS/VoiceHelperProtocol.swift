import Foundation

/// Messages between the app and `SoundsRightVoice`, the helper process that
/// runs Kokoro: one JSON object per line, requests on the helper's stdin and
/// replies on its stdout.
///
/// Compiled into both targets (the helper's copy is a symlink), so the two
/// sides cannot drift apart.
struct VoiceHelperRequest: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Downloads and compiles the model, then marks it installed.
        case install
        case synthesize
        /// Phonemes only, for showing how a word is pronounced.
        case phonemize
    }

    let id: Int
    let kind: Kind
    var text = ""
    var voice = ""
    var speed: Double = 1
}

struct VoiceHelperReply: Codable, Sendable {
    /// One whitespace-separated token of the request's text.
    struct WordTiming: Codable, Sendable {
        let time: Double
        let duration: Double
    }

    let id: Int
    var error: String?
    /// AAC in an MPEG-4 container.
    var audio: Data?
    /// One per token of the request's text, or empty when the spoken words
    /// could not be matched to the written ones.
    var timings: [WordTiming] = []
    var phonemes: String?
}

/// Where the voice model lives, and how both sides know it is complete.
enum VoiceModelStore {
    /// Written last, once every file is downloaded and compiled. The name
    /// carries the package version whose model layout it vouches for.
    static let installedMarkerName = "installed-fluidaudio-0.18.8"

    static func isInstalled(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(installedMarkerName).path)
    }
}
