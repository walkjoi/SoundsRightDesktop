import AppKit
import os
import SwiftUI

enum VoiceModelStatus: Equatable {
    case notInstalled
    case installing
    case ready
    case removing
    case failed(String)
}

/// The voice's download state and the disk space speech takes, for Settings.
/// Outside `AppState` because no lookup depends on it: speech falls back to the
/// macOS voice on its own while the model is missing.
@MainActor
final class VoiceModelController: ObservableObject {
    // MARK: - Published State

    @Published private(set) var status: VoiceModelStatus = .notInstalled
    @Published private(set) var modelBytes: Int?
    @Published private(set) var cachedAudioBytes: Int?

    // MARK: - App Storage

    /// Off once the user removes the voice, so the next launch does not bring
    /// it straight back.
    @AppStorage("voiceDownloadWanted") private var isDownloadWanted = true

    /// The app and macOS build the model was last prepared for.
    @AppStorage("voicePreparedFor") private var preparedFor = ""

    // MARK: - Services

    private let ttsManager: TTSManager
    private let logger = Logger(subsystem: "com.soundsright.desktop", category: "VoiceModelController")

    // MARK: - Lifecycle

    init(ttsManager: TTSManager) {
        self.ttsManager = ttsManager
    }

    /// Downloads the voice in the background on first launch.
    func initialize() async {
        await ttsManager.removeLegacyAudioCache()
        if await ttsManager.isVoiceInstalled {
            status = .ready
            await prepareIfNeeded()
        } else if isDownloadWanted {
            await install()
        }
    }

    // MARK: - Core Actions

    func install() async {
        guard status != .installing, status != .removing else { return }
        isDownloadWanted = true
        status = .installing
        do {
            try await ttsManager.installVoice()
            guard status == .installing else { return }
            status = .ready
            preparedFor = await ttsManager.voicePreparationKey
        } catch {
            // Removing the voice ends a running download; that is no failure.
            guard status == .installing else { return }
            status = .failed(error.localizedDescription)
            logger.error("Voice install failed: \(error.localizedDescription, privacy: .public)")
        }
        await refreshSizes()
    }

    /// Only after an update: doing it on every launch would load a few hundred
    /// megabytes for someone who may not look anything up.
    private func prepareIfNeeded() async {
        let key = await ttsManager.voicePreparationKey
        guard preparedFor != key else { return }
        do {
            try await ttsManager.prepareVoice()
            preparedFor = key
            logger.info("Voice prepared for this build")
        } catch {
            // The next launch tries again; until then lookups load it themselves.
            logger.error("Voice preparation failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func remove() async {
        guard status != .removing else { return }
        isDownloadWanted = false
        status = .removing
        do {
            try await ttsManager.removeVoice()
            status = .notInstalled
        } catch {
            status = .failed(error.localizedDescription)
            logger.error("Voice removal failed: \(error.localizedDescription, privacy: .public)")
        }
        await refreshSizes()
    }

    func clearCachedAudio() async {
        await ttsManager.clearAudioCache()
        await refreshSizes()
    }

    /// Selects the voice model's folder, along with what macOS compiled from it:
    /// the size shown in Settings covers both.
    func revealVoice() {
        // Each folder opens its own window, so the bookkeeping one, a few
        // kilobytes, is left out.
        reveal([AppConstants.voiceModelDirectory] + AppConstants.voiceHelperSystemCaches.prefix(1))
    }

    func revealCachedAudio() {
        reveal([AudioCache.defaultDiskDirectory()].compactMap { $0 })
    }

    private func reveal(_ folders: [URL]) {
        let existing = folders.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    func refreshSizes() async {
        let modelFolders = [AppConstants.voiceModelDirectory] + AppConstants.voiceHelperSystemCaches
        let audioFolders = [AudioCache.defaultDiskDirectory()].compactMap { $0 }
        async let model = Self.bytesOnDisk(in: modelFolders)
        async let audio = Self.bytesOnDisk(in: audioFolders)
        (modelBytes, cachedAudioBytes) = await (model, audio)
    }

    /// Off the main actor: it stats every file.
    nonisolated static func bytesOnDisk(in folders: [URL]) async -> Int {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        return folders.reduce(0) { total, folder in
            let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
            return total + (walker?.compactMap { $0 as? URL } ?? []).reduce(0) { sum, url in
                sum + ((try? url.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
            }
        }
    }
}
