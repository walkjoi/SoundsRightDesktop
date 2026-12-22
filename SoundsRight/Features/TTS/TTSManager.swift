import Foundation
import os

actor TTSManager {
    private let kokoro = KokoroTTSService()
    private let fallbackTTS = FallbackTTSService()
    private let cache = AudioCache()
    private let logger = Logger(subsystem: "com.soundsright.desktop", category: "TTSManager")

    enum TTSResult {
        /// Playable audio plus word timings (empty when the provider sent none).
        case audio(SynthesizedAudio)
        /// Fallback speech has *started*; the payload is the utterance generation.
        /// Completion arrives via the handler passed to `setFallbackFinishedHandler`.
        case fallbackUsed(Int)
        case failed(Error)
    }

    /// Bumped per synthesize call so a superseded call can detect it was overtaken
    /// (the actor is reentrant at every await).
    private var synthesisGeneration = 0

    /// Registers the callback invoked when a fallback utterance ends, with the
    /// utterance generation and whether it finished naturally (vs. cancelled).
    func setFallbackFinishedHandler(_ handler: @escaping @MainActor @Sendable (Int, Bool) -> Void) async {
        await fallbackTTS.setOnFinished(handler)
    }

    func synthesize(text: String, voice: TTSVoice, rate: PlaybackRate) async -> TTSResult {
        synthesisGeneration += 1
        let synthesisID = synthesisGeneration
        let cacheKey = AudioCache.cacheKey(text: text, voice: voice, rate: rate)

        if let cachedAudio = await cache.get(cacheKey) {
            logger.debug("Cache hit for text synthesis")
            return .audio(cachedAudio)
        }

        do {
            let audio = try await kokoro.synthesize(text: text, voice: voice, rate: rate)

            await cache.set(cacheKey, audio)
            logger.info("Kokoro synthesis succeeded")
            return .audio(audio)
        } catch {
            // A superseded or cancelled request must not start fallback speech
            // it can no longer manage. Nor is it worth a warning: a cancelled
            // request ends this way on purpose.
            guard !Task.isCancelled, synthesisID == synthesisGeneration else {
                return .failed(error)
            }

            logger.warning("Kokoro synthesis failed: \(error.localizedDescription, privacy: .public)")

            guard let utteranceGeneration = await fallbackTTS.startSpeaking(text: text, rate: rate) else {
                logger.error("Fallback TTS could not start")
                return .failed(error)
            }

            // Cancellation may have landed while speech was starting; clean up our own
            // utterance (generation-scoped, so a newer utterance is never touched).
            if Task.isCancelled {
                await fallbackTTS.stop(ifGeneration: utteranceGeneration)
                return .failed(error)
            }

            logger.info("Fallback TTS playback started")
            return .fallbackUsed(utteranceGeneration)
        }
    }

    /// Stops any in-progress fallback speech (synthesized audio is stopped via AudioPlayer).
    func stopPlayback() async {
        await fallbackTTS.stop()
    }

    /// Stops fallback speech only if the live utterance still matches `generation`.
    func stopFallback(generation: Int) async {
        await fallbackTTS.stop(ifGeneration: generation)
    }

    func pauseFallback() async {
        await fallbackTTS.pause()
    }

    func resumeFallback() async {
        await fallbackTTS.resume()
    }

    func shutdown() async {
        logger.info("Shutting down TTS manager")
        await fallbackTTS.stop()
        await kokoro.shutdown()
    }

    // MARK: - Pronunciation

    /// How `word` is pronounced in American English, ready to display. Empty
    /// while the voice isn't installed: its lexicon is the source, so that what
    /// is shown is what is spoken.
    func pronunciations(of word: String) async -> [String] {
        if let both = HeteronymResolver.pronunciations(of: word) { return both }
        guard let phonemes = try? await kokoro.phonemes(for: word) else { return [] }
        return [IPAFormatter.display(phonemes)]
    }

    // MARK: - Storage

    var isVoiceInstalled: Bool {
        get async { await kokoro.isInstalled }
    }

    func installVoice() async throws {
        try await kokoro.install()
    }

    var voicePreparationKey: String {
        get async { await kokoro.preparationKey }
    }

    func prepareVoice() async throws {
        try await kokoro.prepare()
    }

    func removeVoice() async throws {
        try await kokoro.uninstall()
    }

    func clearAudioCache() async {
        await cache.clear()
    }

    /// Deletes the audio saved by the online voice earlier versions used. No
    /// current voice can match those entries, so they are only dead weight.
    func removeLegacyAudioCache() {
        guard let folder = AudioCache.legacyDiskDirectory(),
              FileManager.default.fileExists(atPath: folder.path)
        else { return }
        do {
            try FileManager.default.removeItem(at: folder)
            logger.info("Removed the previous voice's audio cache")
        } catch {
            logger.error("Could not remove the old audio cache: \(error.localizedDescription, privacy: .public)")
        }
    }
}
