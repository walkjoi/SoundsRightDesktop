// SoundsRightVoice: runs the Kokoro voice for SoundsRight.
//
// A separate process because Core ML keeps a couple of hundred megabytes
// after its models are unloaded; only exiting returns that to the system. The
// app starts it for a lookup, keeps it while it is being used, and closes its
// stdin to end it. If the app dies, stdin closes too, so no helper outlives it.
//
// Usage: SoundsRightVoice <model directory>

import AVFoundation
import FluidAudio
import Foundation

/// Reads requests until stdin closes.
func serve(modelDirectory: URL, output: FileHandle) async {
    let speaker = Speaker(modelDirectory: modelDirectory)
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()

    while let line = readLine(strippingNewline: true) {
        guard let request = try? decoder.decode(VoiceHelperRequest.self, from: Data(line.utf8)) else { continue }
        let reply = await speaker.reply(to: request)
        guard var bytes = try? encoder.encode(reply) else { continue }
        bytes.append(UInt8(ascii: "\n"))
        do {
            try output.write(contentsOf: bytes)
        } catch {
            return // The app is gone.
        }
    }
}

actor Speaker {
    private let modelDirectory: URL
    private var loaded: KokoroAneManager?

    /// The space between words in Kokoro's vocabulary, and the marker around
    /// each separately synthesized chunk. Either one ends a word.
    private static let wordSeparators: Set<Int32> = [0, 16]
    /// One acoustic frame of `predictedDurations`.
    private static let secondsPerFrame = 0.025

    init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
    }

    enum SpeakerError: LocalizedError {
        case notInstalled
        case audioEncodingFailed

        var errorDescription: String? {
            switch self {
            case .notInstalled: return "The voice model is not installed."
            case .audioEncodingFailed: return "The speech could not be encoded."
            }
        }
    }

    func reply(to request: VoiceHelperRequest) async -> VoiceHelperReply {
        var reply = VoiceHelperReply(id: request.id)
        do {
            switch request.kind {
            case .install:
                try await install()
            case .synthesize:
                let manager = try await manager()
                let text = await weakened(request.text, manager: manager)
                let result = try await manager.synthesizeDetailed(
                    text: text, voice: request.voice, speed: Float(request.speed)
                )
                let silence = Self.leadingSilence(in: result)
                reply.audio = try Self.encode(result, droppingFirst: silence)
                reply.timings = await timings(
                    for: text,
                    result: result,
                    offset: Double(silence) / Double(result.sampleRate),
                    manager: manager
                )
            case .phonemize:
                let manager = try await manager()
                reply.phonemes = try await manager.englishPhonemes(
                    for: weakened(request.text, manager: manager)
                )
            }
        } catch {
            reply.error = error.localizedDescription
        }
        return reply
    }

    private func weakened(_ text: String, manager: KokoroAneManager) async -> String {
        await FunctionWords.weakened(text) { word in
            try? await manager.englishPhonemes(for: word)
        }
    }

    // MARK: - Model

    private func manager() async throws -> KokoroAneManager {
        // Loading would otherwise start a download nobody asked for.
        guard VoiceModelStore.isInstalled(in: modelDirectory) else { throw SpeakerError.notInstalled }
        return try await load()
    }

    private func load() async throws -> KokoroAneManager {
        if let loaded { return loaded }
        // Noise and tail on the CPU without the folded generator: a third of
        // the disk and a quarter of the memory of the default route, for the
        // same audio at nearly the same speed.
        let manager = KokoroAneManager(
            variant: .english,
            defaultVoice: "af_bella",
            directory: modelDirectory,
            computeUnits: .aneTailCpu,
            version: .v3,
            foldedGenerator: false
        )
        try await manager.initialize(preloadVoices: ["af_bella", "am_michael"])
        let lexicon = Heteronyms.placeholderLexicon
            .merging(Heteronyms.technicalTerms) { first, _ in first }
            .merging(FunctionWords.lexicon) { first, _ in first }
        await manager.setEnglishCustomLexicon(lexicon)
        removeOutdatedSystemCaches()
        loaded = manager
        return manager
    }

    private func install() async throws {
        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
        let manager = try await load()
        // Proves the model speaks before it is marked usable.
        _ = try await manager.synthesizeDetailed(text: "Ready.")
        try removeCompiledSources()
        // The downloads are on disk as the model; a second copy is waste.
        URLCache.shared.removeAllCachedResponses()
        try Data().write(to: modelDirectory.appendingPathComponent(VoiceModelStore.installedMarkerName))
    }

    /// Deletes each `.mlpackage` that has been compiled: only the compiled copy
    /// is loaded from then on, and the source doubles the space.
    private func removeCompiledSources() throws {
        let files = FileManager.default
        guard let walker = files.enumerator(at: modelDirectory, includingPropertiesForKeys: nil) else { return }
        let sources = walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "mlpackage" }
        for source in sources {
            let compiled = source.deletingPathExtension().appendingPathExtension("mlmodelc")
            if files.fileExists(atPath: compiled.path) {
                try files.removeItem(at: source)
            }
        }
    }

    /// Core ML keeps this process's device-specific compilation in one folder per
    /// macOS build and never removes the ones a system update leaves behind.
    private func removeOutdatedSystemCaches() {
        let files = FileManager.default
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        guard sysctlbyname("kern.osversion", &build, &size, nil, 0) == 0,
              let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        let current = String(cString: build)
        let folder = caches.appendingPathComponent("SoundsRightVoice/com.apple.e5rt.e5bundlecache")
        // Without the current build's folder the layout is not the one known
        // here, so nothing is safe to call outdated.
        guard let builds = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
              builds.contains(where: { $0.lastPathComponent == current })
        else { return }
        for url in builds where url.lastPathComponent != current {
            try? files.removeItem(at: url)
        }
    }

    // MARK: - Word Timings

    /// Start and length of each written word, from the durations the model
    /// itself used. A written word can be several spoken ones ("AI", "$5"), so
    /// each is phonemized alone to count them. If the totals disagree the
    /// answer is no timings, never highlighting that drifts.
    private func timings(
        for text: String, result: KokoroAneSynthesisResult, offset: Double, manager: KokoroAneManager
    ) async -> [VoiceHelperReply.WordTiming] {
        guard result.inputIds.count == result.predictedDurations.count else { return [] }

        var spoken: [(start: Double, end: Double)] = []
        var clock = 0.0
        var wordStart: Double?
        for (id, frames) in zip(result.inputIds, result.predictedDurations) {
            if Self.wordSeparators.contains(id) {
                if let start = wordStart { spoken.append((start, clock)) }
                wordStart = nil
            } else if wordStart == nil {
                wordStart = clock
            }
            clock += Double(frames) * Self.secondsPerFrame
        }
        if let start = wordStart { spoken.append((start, clock)) }

        var timings: [VoiceHelperReply.WordTiming] = []
        var next = 0
        for token in text.split(whereSeparator: \.isWhitespace) {
            var count = 0
            // Lone punctuation is spoken as a pause on the word before it.
            if token.contains(where: { $0.isLetter || $0.isNumber }) {
                let phonemes = try? await manager.englishPhonemes(for: String(token))
                count = phonemes?.split(separator: " ").count ?? 0
            }
            guard next + count <= spoken.count else { return [] }
            let start = next < spoken.count ? spoken[next].start : clock
            let end = count > 0 ? spoken[next + count - 1].end : start
            timings.append(.init(time: max(0, start - offset), duration: end - start))
            next += count
        }
        return next == spoken.count ? timings : []
    }

    // MARK: - Encoding

    /// Samples to drop so speech starts almost at once: the model opens with
    /// close to half a second of silence, which reads as lag after a hotkey.
    private static func leadingSilence(in result: KokoroAneSynthesisResult) -> Int {
        guard let onset = result.samples.firstIndex(where: { abs($0) > 0.01 }) else { return 0 }
        return max(0, onset - result.sampleRate * 6 / 100)
    }

    /// AAC in a Core Audio file, a fraction of the size of the raw samples.
    /// `AVAudioFile` only writes to disk, so this goes through a file that is
    /// gone on return.
    private static func encode(_ result: KokoroAneSynthesisResult, droppingFirst silence: Int) throws -> Data {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundsRightVoice-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }

        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: result.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000
            ])
            let samples = result.samples.dropFirst(silence)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(samples.count)
            ), let channel = buffer.floatChannelData?[0] else {
                throw SpeakerError.audioEncodingFailed
            }
            samples.withUnsafeBufferPointer { samples in
                if let base = samples.baseAddress { channel.update(from: base, count: samples.count) }
            }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            try file.write(from: buffer)
        } // Releasing the file is what finalizes it.
        return removingPadding(from: try Data(contentsOf: url))
    }

    /// Drops the `free` chunks Core Audio reserves for later edits, which are
    /// larger than a spoken word. Chunks in this format do not refer to each
    /// other by position. Anything unexpected returns the file untouched.
    private static func removingPadding(from file: Data) -> Data {
        let bytes = [UInt8](file)
        guard bytes.count > 8, bytes.starts(with: Array("caff".utf8)) else { return file }
        var output = Array(bytes[0..<8])
        var offset = 8
        while offset < bytes.count {
            guard offset + 12 <= bytes.count else { return file }
            let size = bytes[(offset + 4)..<(offset + 12)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard size <= UInt64(bytes.count - offset - 12) else { return file }
            let end = offset + 12 + Int(size)
            if !bytes[offset..<(offset + 4)].elementsEqual("free".utf8) {
                output += bytes[offset..<end]
            }
            offset = end
        }
        return Data(output)
    }
}

// MARK: - Entry Point

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: SoundsRightVoice <model directory>\n".utf8))
    exit(64)
}

// Replies get a private descriptor and stdout becomes stderr, so a library's
// stray print can never land in the middle of the protocol.
let replyDescriptor = dup(STDOUT_FILENO)
dup2(STDERR_FILENO, STDOUT_FILENO)
signal(SIGPIPE, SIG_IGN)

await serve(
    modelDirectory: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true),
    output: FileHandle(fileDescriptor: replyDescriptor, closeOnDealloc: false)
)
