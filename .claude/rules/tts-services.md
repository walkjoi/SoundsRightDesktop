---
paths:
  - "SoundsRight/Features/TTS/**/*.swift"
---

# TTS Service Conventions

- `TTSManager` and `KokoroTTSService` are Swift `actor`s. `FallbackTTSService` is a `@MainActor` NSObject subclass — it must conform to `AVSpeechSynthesizerDelegate`, which actors cannot; its `nonisolated` delegate callbacks hop back onto the main actor.
- `TTSManager` is the only type that UI code should interact with for synthesis *and* playback control of fallback speech (`stopPlayback`, `pauseFallback`, `resumeFallback`). Individual services (`KokoroTTSService`, `FallbackTTSService`) are internal implementation details; `VoiceModelController` is the settings-facing owner of the download and of storage cleanup, and goes through `TTSManager` too.
- `TTSManager.synthesize()` returns a `TTSResult` enum (`.audio(SynthesizedAudio)` — audio bytes plus `WordBoundary` timings for read-along — `.fallbackUsed`, `.failed`). Callers must handle all three cases. `.fallbackUsed(Int)` means fallback speech *started*; the payload is the utterance generation — completion arrives through the handler registered with `setFallbackFinishedHandler` as `(generation, finishedNaturally)`. Callers that discover they were superseded after `synthesize` returns must call `stopFallback(generation:)` with that payload so an orphaned utterance is silenced without touching a newer one. `.failed` is returned when Kokoro fails and fallback speech cannot start (or the request was superseded/cancelled before fallback started).
- Audio caching uses `AudioCache` (two-tier: in-memory LRU + binary `.srtts` files under Application Support, size-capped) with a composite key of text + voice + playback rate. Cached entries include word boundaries. Always check cache before calling any TTS provider.
- Speech is on-device only. Never add a provider that sends the text anywhere.
- Kokoro runs in the `SoundsRightVoice` helper process because Core ML does not return its memory until the process exits. Every path that lets go of a helper goes through `helperEnded`, and every request ends in `finish`; keep it that way, or processes and continuations leak.
- `Heteronyms.swift` and `VoiceHelperProtocol.swift` are compiled into both targets through symlinks in `SoundsRightVoice/`.
- FluidAudio is pinned to an exact version in `Package.swift` and `project.yml`. Changing it means changing `VoiceModelStore.installedMarkerName` as well.
- `FallbackTTSService` uses `AVSpeechSynthesizer` with an explicit `en-US` voice and plays audio directly (no `Data` returned). This is the last resort in the chain. Its rate mapping switches exhaustively over `PlaybackRate` — adding a rate case must update the mapping.
