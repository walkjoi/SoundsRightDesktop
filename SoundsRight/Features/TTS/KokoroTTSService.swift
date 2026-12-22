import Foundation
import os

/// Speaks through Kokoro in the `SoundsRightVoice` helper process, entirely on
/// this Mac. The helper is started for the first request, kept while lookups
/// keep coming, and ended after `AppConstants.voiceIdleTimeout` without one, which
/// is what gives its memory back.
actor KokoroTTSService {
    enum KokoroError: LocalizedError {
        case notInstalled
        case helperMissing
        case helperStopped
        case timedOut
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notInstalled: return "The voice isn't downloaded yet"
            case .helperMissing: return "The voice component is missing from this copy of SoundsRight"
            case .helperStopped: return "The voice stopped unexpectedly"
            case .timedOut: return "The voice took too long to respond"
            case .failed(let message): return message
            }
        }
    }

    // MARK: - State

    private struct Helper {
        let process: Process
        let input: FileHandle
        let output: FileHandle
        let generation: Int
    }

    private struct PendingRequest {
        let continuation: CheckedContinuation<VoiceHelperReply, Error>
        let timeout: Task<Void, Never>
    }

    private var helper: Helper?
    private var helperGeneration = 0
    private var nextRequestID = 0
    private var pending: [Int: PendingRequest] = [:]
    /// Counts replies, so a slow helper can be told from a stuck one.
    private var repliesReceived = 0
    private var idleTask: Task<Void, Never>?
    private var installTask: Task<Void, Error>?

    private let modelDirectory: URL
    private let helperURL: URL?
    private let systemCaches: [URL]
    private let idleTimeout: TimeInterval
    private let logger = Logger(subsystem: "com.soundsright.desktop", category: "KokoroTTSService")

    // MARK: - Lifecycle

    init(
        modelDirectory: URL = AppConstants.voiceModelDirectory,
        helperURL: URL? = Bundle.main.url(forAuxiliaryExecutable: AppConstants.voiceHelperName),
        systemCaches: [URL] = AppConstants.voiceHelperSystemCaches,
        idleTimeout: TimeInterval = AppConstants.voiceIdleTimeout
    ) {
        self.modelDirectory = modelDirectory
        self.helperURL = helperURL
        self.systemCaches = systemCaches
        self.idleTimeout = idleTimeout
    }

    var isInstalled: Bool { VoiceModelStore.isInstalled(in: modelDirectory) }

    /// Process ID of the running helper, for tests.
    var helperProcessID: Int32? { helper?.process.processIdentifier }

    func shutdown() {
        stopHelper()
    }

    // MARK: - Core Actions

    func synthesize(text: String, voice: TTSVoice, rate: PlaybackRate) async throws -> SynthesizedAudio {
        let reply = try await sendIfInstalled(
            .synthesize,
            text: HeteronymResolver.spokenText(for: text),
            voice: voice.rawValue,
            speed: rate.rawValue,
            timeout: AppConstants.voiceSynthesisTimeout
        )
        guard let audio = reply.audio, !audio.isEmpty else {
            throw KokoroError.failed("The voice returned no audio")
        }
        // The helper's timings are positional; the words are the ones on screen.
        let words = text.split(whereSeparator: \.isWhitespace)
        let boundaries = words.count == reply.timings.count
            ? zip(words, reply.timings).map { WordBoundary(time: $1.time, duration: $1.duration, text: String($0)) }
            : []
        return SynthesizedAudio(data: audio, wordBoundaries: boundaries)
    }

    /// The phonemes the voice would use for `word`, in Misaki notation.
    func phonemes(for word: String) async throws -> String {
        let reply = try await sendIfInstalled(
            .phonemize, text: word, timeout: AppConstants.voicePhonemeTimeout
        )
        guard let phonemes = reply.phonemes, !phonemes.isEmpty else {
            throw KokoroError.failed("No pronunciation found")
        }
        return phonemes
    }

    /// Downloads the model unless it is already here. Concurrent callers share
    /// one download.
    func install() async throws {
        guard !isInstalled else { return }
        if installTask == nil {
            installTask = Task {
                let reply = try await self.send(.install, timeout: AppConstants.voiceInstallTimeout)
                if let error = reply.error { throw KokoroError.failed(error) }
            }
        }
        defer { installTask = nil }
        try await installTask?.value
        logger.info("Voice model installed")
    }

    /// Identifies the pairing macOS prepares the model for. The first load by a
    /// new helper build, or on a new macOS build, takes about ten seconds;
    /// every later one takes a quarter of a second.
    var preparationKey: String {
        let attributes = helperURL.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(ProcessInfo.processInfo.operatingSystemVersionString)|\(modified)"
    }

    /// Loads the model once with time to spare, so that slow first load does not
    /// land on a lookup.
    func prepare() async throws {
        _ = try await sendIfInstalled(.phonemize, text: "ready", timeout: AppConstants.voicePreparationTimeout)
    }

    /// Deletes the model and everything macOS cached for the helper. Also stops
    /// a download that is still running.
    func uninstall() async throws {
        // First, so a lookup arriving while this waits cannot start a helper on
        // files that are about to go.
        try? FileManager.default.removeItem(
            at: modelDirectory.appendingPathComponent(VoiceModelStore.installedMarkerName)
        )
        let process = helper?.process
        stopHelper()
        // Its files are deleted next; a live helper could write them back.
        if let process {
            process.terminate()
            await Self.waitForExit(of: process)
        }
        for url in [modelDirectory] + systemCaches
        where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        logger.info("Voice model removed")
    }

    // MARK: - Requests

    private func sendIfInstalled(
        _ kind: VoiceHelperRequest.Kind,
        text: String,
        voice: String = "",
        speed: Double = 1,
        timeout: TimeInterval
    ) async throws -> VoiceHelperReply {
        guard isInstalled else { throw KokoroError.notInstalled }
        let reply = try await send(kind, text: text, voice: voice, speed: speed, timeout: timeout)
        if let error = reply.error { throw KokoroError.failed(error) }
        return reply
    }

    private func send(
        _ kind: VoiceHelperRequest.Kind,
        text: String = "",
        voice: String = "",
        speed: Double = 1,
        timeout: TimeInterval
    ) async throws -> VoiceHelperReply {
        try Task.checkCancellation()
        let helper = try runningHelper()
        idleTask?.cancel()
        idleTask = nil

        nextRequestID += 1
        let id = nextRequestID
        var line = try JSONEncoder().encode(
            VoiceHelperRequest(id: id, kind: kind, text: text, voice: voice, speed: speed)
        )
        line.append(UInt8(ascii: "\n"))

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.requestTimedOut(id, generation: helper.generation)
                }
                pending[id] = PendingRequest(continuation: continuation, timeout: timeoutTask)
                do {
                    try helper.input.write(contentsOf: line)
                } catch {
                    helperEnded(generation: helper.generation)
                }
            }
        } onCancel: {
            Task { await self.finish(id, with: .failure(CancellationError())) }
        }
    }

    /// The only place a request ends, so its continuation resumes exactly once.
    private func finish(_ id: Int, with result: Result<VoiceHelperReply, Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.continuation.resume(with: result)
        scheduleIdleStop()
    }

    private func received(_ reply: VoiceHelperReply) {
        repliesReceived += 1
        finish(reply.id, with: .success(reply))
    }

    /// Gives up on the request but not yet on the helper: the first load after
    /// a macOS update recompiles the model, and killing it then would start
    /// that over on every lookup. Only one that stays silent is replaced.
    private func requestTimedOut(_ id: Int, generation: Int) {
        guard pending[id] != nil else { return }
        logger.error("Voice helper is slow to respond")
        finish(id, with: .failure(KokoroError.timedOut))
        let repliesBefore = repliesReceived
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(AppConstants.voiceStuckTimeout * 1_000_000_000))
            await self?.replaceIfStuck(generation: generation, repliesBefore: repliesBefore)
        }
    }

    private func replaceIfStuck(generation: Int, repliesBefore: Int) {
        guard let helper, helper.generation == generation, repliesReceived == repliesBefore else { return }
        logger.error("Voice helper is stuck, ending it")
        helper.process.terminate()
        helperEnded(generation: generation)
    }

    // MARK: - Helper Process

    private func runningHelper() throws -> Helper {
        if let helper, helper.process.isRunning { return helper }
        if let stale = helper { helperEnded(generation: stale.generation) }
        guard let helperURL, FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            throw KokoroError.helperMissing
        }

        helperGeneration += 1
        let generation = helperGeneration
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = helperURL
        process.arguments = [modelDirectory.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { await self?.helperEnded(generation: generation) }
        }
        // Writing to a helper that just died must be an error, not a SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let lines = LineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                // End of file; left installed, the handler would spin.
                handle.readabilityHandler = nil
                return
            }
            for line in lines.append(chunk) {
                guard let reply = try? JSONDecoder().decode(VoiceHelperReply.self, from: line) else { continue }
                Task { await self?.received(reply) }
            }
        }

        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        let started = Helper(
            process: process,
            input: input.fileHandleForWriting,
            output: output.fileHandleForReading,
            generation: generation
        )
        helper = started
        logger.info("Voice helper started")
        return started
    }

    private func scheduleIdleStop() {
        idleTask?.cancel()
        idleTask = nil
        guard pending.isEmpty, helper != nil else { return }
        idleTask = Task { [weak self, idleTimeout] in
            try? await Task.sleep(nanoseconds: UInt64(idleTimeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.stopIfIdle()
        }
    }

    private func stopIfIdle() {
        guard pending.isEmpty else { return }
        logger.info("Voice helper idle, stopping it")
        stopHelper()
    }

    /// Closing stdin is the helper's cue to exit.
    private func stopHelper() {
        guard let generation = helper?.generation else { return }
        helperEnded(generation: generation)
    }

    /// Lets go of a helper: closes its pipes and fails whatever it still owed.
    private func helperEnded(generation: Int) {
        guard let ended = helper, ended.generation == generation else { return }
        helper = nil
        idleTask?.cancel()
        idleTask = nil
        ended.output.readabilityHandler = nil
        try? ended.input.close()
        try? ended.output.close()
        for id in Array(pending.keys) {
            finish(id, with: .failure(KokoroError.helperStopped))
        }
    }

    private static func waitForExit(of process: Process) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while process.isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

/// Collects pipe output into whole lines. The readability handler runs on one
/// system queue at a time; the lock is what makes that safe to rely on.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ chunk: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Data(buffer[buffer.startIndex..<newline]))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        return lines
    }
}
