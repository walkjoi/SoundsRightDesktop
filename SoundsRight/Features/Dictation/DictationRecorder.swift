import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os

/// Captures microphone audio into memory as mono 16 kHz Float32.
///
/// Nothing is written to disk. `DictationController` decides — per activation,
/// from which shortcut fired — whether the returned samples are also saved as a
/// WAV; the default path drops them as soon as the transcript is produced.
///
/// Capture runs through an input-only Audio Queue, deliberately not
/// `AVAudioEngine`. On macOS the engine's input node runs on an aggregate of the
/// default input *and* output devices, so it drives the output as well. With a
/// Bluetooth headset both are the same device: opening its microphone moves it
/// to the hands-free profile, the engine stops itself on the format change, and
/// a restarted engine starts the output again — which pulls the headset back to
/// A2DP and tears the hands-free link down. Not one buffer ever arrives. An
/// input queue opens only the microphone, and converts to 16 kHz mono itself.
@MainActor
final class DictationRecorder {

    // MARK: - Published State

    /// Smoothed 0...1 input level, for the HUD meter.
    private(set) var level: Float = 0
    private(set) var isRecording = false

    /// Captured duration so far, derived from the sample count so it can never
    /// drift away from the audio the transcriber will actually see.
    var elapsed: TimeInterval { sink.duration(atSampleRate: AppConstants.dictationSampleRate) }

    // MARK: - Services

    /// Built fresh by every `start()` and disposed by `teardown()`. A new queue
    /// binds to whatever the default input is at that moment, so a microphone
    /// connected — or picked in System Settings → Sound — after launch is used.
    private var queue: AudioQueueRef?
    private let sink = SampleSink()
    /// Where the queue delivers filled buffers: a serial queue of our own rather
    /// than the main actor, so a busy UI never holds capture up.
    private let captureQueue = DispatchQueue(
        label: "com.soundsright.desktop.dictation-capture",
        qos: .userInitiated
    )
    private var meterTask: Task<Void, Never>?
    /// When the current recording started, to tell a dead microphone apart
    /// from a tap that was simply too quick.
    private var startedAt: ContinuousClock.Instant?

    /// Invoked on the main actor whenever the level or elapsed time changes, so
    /// the HUD can redraw without the recorder having to be an ObservableObject.
    var onMeterUpdate: (@MainActor (Float, TimeInterval) -> Void)?
    /// Fired when the max-duration ceiling stops an unattended recording.
    var onDurationLimitReached: (@MainActor () -> Void)?

    private let logger = Logger(subsystem: "com.soundsright.desktop", category: "DictationRecorder")

    // MARK: - Permission

    /// Requests microphone access, returning the resulting authorization.
    /// Prompting is the only public API that registers the app in the
    /// Microphone list, so it runs even when the answer is already known.
    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    static var hasMicrophoneAccess: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    // MARK: - Core Actions

    func start() throws {
        guard !isRecording else { return }

        // Asked of CoreAudio directly: a Mac mini or Mac Studio has no built-in
        // microphone, so with the headset off there is nothing to record from.
        guard let device = Self.defaultInputDevice else {
            throw DictationError.noAudioInput
        }

        // Capacity is claimed here, on the main actor, rather than left to grow
        // under the capture callback, where a reallocation would copy everything
        // captured so far while holding the sink's lock.
        sink.reset(reservingSamples: Int(
            AppConstants.dictationSampleRate * AppConstants.dictationCaptureReserveDuration
        ))

        var format = Self.captureFormat
        var newQueue: AudioQueueRef?
        let callback = Self.makeInputCallback(
            sink: sink,
            limit: Int(AppConstants.dictationMaxDuration * AppConstants.dictationSampleRate)
        )
        var status = AudioQueueNewInputWithDispatchQueue(&newQueue, &format, 0, captureQueue, callback)
        guard status == noErr, let newQueue else {
            throw DictationError.recordingFailed("Could not open the microphone (error \(status)).")
        }

        // Several short buffers: one is always free for the device to fill while
        // the others are handed over, and a short buffer bounds how much of the
        // tail a stop can cut off.
        let framesPerBuffer = UInt32(AppConstants.dictationSampleRate * AppConstants.dictationCaptureBufferDuration)
        for _ in 0..<AppConstants.dictationCaptureBufferCount {
            var buffer: AudioQueueBufferRef?
            status = AudioQueueAllocateBuffer(newQueue, framesPerBuffer * format.mBytesPerFrame, &buffer)
            guard status == noErr, let buffer else {
                AudioQueueDispose(newQueue, true)
                throw DictationError.recordingFailed("Could not allocate capture buffers (error \(status)).")
            }
            AudioQueueEnqueueBuffer(newQueue, buffer, 0, nil)
        }

        let opening = ContinuousClock.now
        status = AudioQueueStart(newQueue, nil)
        guard status == noErr else {
            AudioQueueDispose(newQueue, true)
            throw DictationError.recordingFailed("Could not start the microphone (error \(status)).")
        }

        queue = newQueue
        isRecording = true
        startedAt = .now
        startMetering()
        logger.info("""
        Dictation recording started: \(Self.transportName(of: device), privacy: .public) input \
        at \(Self.nominalSampleRate(of: device), privacy: .public) Hz, \
        opened in \(opening.duration(to: .now), privacy: .public)
        """)
    }

    /// Stops capture and returns the clip. A short tail is captured first so the
    /// final syllable — released at the same moment as the hotkey — survives.
    ///
    /// Throws `noAudioCaptured` when capture ran long enough that a silent
    /// device is the only explanation for an empty clip; a quicker stop falls
    /// through and is rejected downstream as too short.
    func finish() async throws -> DictationAudio {
        guard isRecording else {
            return DictationAudio(samples: [], sampleRate: AppConstants.dictationSampleRate)
        }

        try? await Task.sleep(nanoseconds: UInt64(AppConstants.dictationStopTailDuration * 1_000_000_000))
        let ranFor = startedAt.map { $0.duration(to: .now) } ?? .zero
        teardown()

        let audio = DictationAudio(
            samples: sink.drain(),
            sampleRate: AppConstants.dictationSampleRate
        )
        logger.info("Dictation recording finished: \(String(format: "%.2f", audio.duration), privacy: .public)s")

        if audio.samples.isEmpty, ranFor >= .seconds(AppConstants.dictationNoAudioTimeout) {
            logger.error("Input delivered no audio in \(ranFor, privacy: .public) of recording")
            throw DictationError.noAudioCaptured
        }
        return audio
    }

    /// Stops capture and throws the audio away (Esc, or a failed activation).
    func cancel() {
        guard isRecording else { return }
        teardown()
        sink.reset()
        logger.info("Dictation recording cancelled")
    }

    // MARK: - Helpers

    private func teardown() {
        isRecording = false
        startedAt = nil
        meterTask?.cancel()
        meterTask = nil
        level = 0

        guard let queue else { return }
        self.queue = nil
        AudioQueueStop(queue, true)
        // Callbacks already dispatched run against a stopped queue, where
        // re-enqueueing fails harmlessly; draining them here means none can run
        // against a disposed one.
        captureQueue.sync {}
        AudioQueueDispose(queue, true)
    }

    /// 16 kHz mono Float32, the format every transcriber here consumes. The
    /// queue converts from whatever the device runs at.
    private static var captureFormat: AudioStreamBasicDescription {
        let bytesPerSample = UInt32(MemoryLayout<Float>.size)
        return AudioStreamBasicDescription(
            mSampleRate: AppConstants.dictationSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerSample,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerSample,
            mChannelsPerFrame: 1,
            mBitsPerChannel: bytesPerSample * 8,
            mReserved: 0
        )
    }

    /// Built outside the main actor: the queue calls it on `captureQueue`.
    private nonisolated static func makeInputCallback(
        sink: SampleSink,
        limit: Int
    ) -> AudioQueueInputCallbackBlock {
        return { queue, buffer, _, _, _ in
            let frameCount = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
            if frameCount > 0 {
                let samples = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
                sink.append(UnsafeBufferPointer(start: samples, count: frameCount), limit: limit)
            }
            // Hand the buffer back for the device to fill again. Once the queue
            // is stopped this fails harmlessly, which is what ends the cycle.
            AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }
    }

    /// The input device macOS currently records from, if there is one.
    private static var defaultInputDevice: AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    /// "Bluetooth", "USB", "BuiltIn"… — logged with every recording, because
    /// capture problems are almost always specific to one kind of device.
    private static func transportName(of device: AudioDeviceID) -> String {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else {
            return "unknown"
        }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBuiltIn: return "BuiltIn"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        case kAudioDeviceTransportTypeAggregate: return "Aggregate"
        case kAudioDeviceTransportTypeContinuityCaptureWired,
             kAudioDeviceTransportTypeContinuityCaptureWireless: return "Continuity"
        default: return "other(\(transport))"
        }
    }

    private static func nominalSampleRate(of device: AudioDeviceID) -> Double {
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr else { return 0 }
        return rate
    }

    private func startMetering() {
        meterTask?.cancel()
        meterTask = Task { @MainActor [weak self] in
            var reportedFirstAudio = false
            while !Task.isCancelled {
                guard let self, self.isRecording else { return }

                // Attack fast, release slow: a meter that decays at the same
                // rate it rises reads as jitter rather than as speech.
                let instant = self.sink.recentLevel()
                self.level = instant > self.level
                    ? instant
                    : self.level * 0.82 + instant * 0.18

                let elapsed = self.elapsed
                self.onMeterUpdate?(self.level, elapsed)

                // A Bluetooth headset needs time to bring its hands-free link up;
                // how long is worth knowing when speech goes missing at the start.
                if !reportedFirstAudio, elapsed > 0, let startedAt = self.startedAt {
                    reportedFirstAudio = true
                    self.logger.info("First audio arrived after \(startedAt.duration(to: .now), privacy: .public)")
                }

                if elapsed >= AppConstants.dictationMaxDuration {
                    self.logger.info("Dictation hit the duration ceiling — stopping")
                    self.onDurationLimitReached?()
                    return
                }

                try? await Task.sleep(nanoseconds: AppConstants.dictationMeterIntervalNanoseconds)
            }
        }
    }
}

// MARK: - Sample Sink

/// Lock-guarded accumulator shared between the capture callback and the main
/// actor. `@unchecked Sendable` is deliberate: the callback has to hand its
/// buffer back to the queue before returning, so it cannot await an actor, and
/// an explicit lock is the correct tool.
private final class SampleSink: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    /// How much room `reset` claims up front, so a typical dictation never
    /// reallocates while capture is running.
    private var reservedSamples = 0
    /// Peak of the most recent buffer, for the level meter.
    private var lastBufferPeak: Float = 0

    func append(_ buffer: UnsafeBufferPointer<Float>, limit: Int) {
        guard let base = buffer.baseAddress, !buffer.isEmpty else { return }

        // Vectorized, and computed for every buffer whether or not the meter
        // reads it, so it stays outside the lock.
        var peak: Float = 0
        vDSP_maxmgv(base, 1, &peak, vDSP_Length(buffer.count))

        lock.lock()
        defer { lock.unlock() }

        lastBufferPeak = peak
        guard samples.count < limit else { return }
        let room = limit - samples.count
        samples.append(contentsOf: UnsafeBufferPointer(start: base, count: min(buffer.count, room)))
    }

    func recentLevel() -> Float {
        lock.lock()
        defer { lock.unlock() }
        // Speech peaks well below full scale; ×2.2 makes normal talking fill
        // most of the meter without clipping the display on loud syllables.
        return min(1, lastBufferPeak * 2.2)
    }

    func duration(atSampleRate sampleRate: Double) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / sampleRate
    }

    /// Hands over the captured samples and empties the sink.
    func drain() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let captured = samples
        samples = []
        samples.reserveCapacity(reservedSamples)
        lastBufferPeak = 0
        return captured
    }

    func reset(reservingSamples: Int? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let reservingSamples {
            reservedSamples = reservingSamples
        }
        samples = []
        samples.reserveCapacity(reservedSamples)
        lastBufferPeak = 0
    }
}
