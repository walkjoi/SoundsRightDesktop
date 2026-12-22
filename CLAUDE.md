# SoundsRight Desktop

macOS menu bar app (Swift 5.9, SwiftUI, macOS 15+) that reads the currently selected text aloud in American English with Chinese translation, and dictates speech into any app. Three activation flows, each with a global hotkey: Translation (⌘⌥X, floating panel fixed at screen center, transient unless pinned), Sound Only (⌘⌥Z, compact HUD at the cursor, promotable to the full panel via its expand button), and Dictation (⌃\`, HUD at the caret, text pasted where the cursor is). While Translation or Sound Only is loading or playing speech, Esc stops it and closes the panel/HUD. All are also reachable from the menu bar dropdown, which additionally lists recent lookups and recent dictations. An optional hover trigger (Settings → General → Activation, default off) fires the Translation flow automatically after text is selected with the mouse and the pointer briefly rests (`HoverTriggerMonitor`); keyboard shortcuts stay active either way, and hover-trigger failures are silent instead of toasting. Uses XcodeGen (`project.yml`) to generate the Xcode project; a SwiftPM path (`Scripts/build-app.sh`) builds the app bundle without an Apple Developer account.

## Build & Run

### With Xcode (canonical)

Requires Xcode 15+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# Generate Xcode project (after changing project.yml or adding files)
xcodegen generate

# Build from command line
xcodebuild -scheme SoundsRight -configuration Debug build
```

### Without an Apple Developer account (SwiftPM)

```bash
./Scripts/build-app.sh          # release; pass `debug` for a debug build
./Scripts/setup-signing.sh      # optional, once: stable signing identity (see below)
```

Runs `swift build` on the root `Package.swift`, assembles `build.noindex/SoundsRight.app` by hand, and signs it (the `.noindex` directory name keeps Spotlight/Launchpad from listing the artifact as a duplicate of the installed app). Notes:

- Full Xcode is required, but it need not be the active developer directory: when `xcode-select` points at the Command Line Tools, the script sets `DEVELOPER_DIR` to `/Applications/Xcode.app` itself. The macOS 27 SDK ships SwiftUI's `@State` as a macro whose `SwiftUIMacros` plugin is bundled only with Xcode, so a CLT-only toolchain cannot compile any SwiftUI view ("external macro implementation type 'SwiftUIMacros.StateMacro' could not be found").
- The bundle holds two executables: the app and `SoundsRightVoice`, the helper that runs the Kokoro voice. The script signs the helper before the app.
- KeyboardShortcuts comes from the vendored copy at `Vendor/KeyboardShortcuts` (2.4.0, with its `#Preview` blocks and the unused `globalKeyboardShortcut(_:)` modifier stripped). Xcode builds pull upstream via `project.yml`.
- Signing: the script uses an `Apple Development` identity if the keychain has one, else the self-signed `SoundsRight Dev` identity that `Scripts/setup-signing.sh` creates, else ad-hoc. macOS pins the Accessibility grant to the signer, so only ad-hoc builds lose it on every rebuild; if hotkeys go dead after one, re-grant in System Settings → Privacy & Security → Accessibility.
- `swift build` doesn't compile asset catalogs, so the script packs the icon PNGs by hand (see Icons under When Making Changes).

### Tests

`SoundsRightTests/` is an XCTest target covering the pure logic (transcript cleanup, two-language arbitration, WAV encoding, the audio cache's disk container, dictation routing and warmup through stub engines, playback subject filtering and rate changes, heteronyms and IPA, dictionary parsing, the voice helper's lifecycle against a stub script). Running it needs Xcode and, without a signing team, ad-hoc flags:

```bash
xcodebuild -scheme SoundsRight -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO test
```

`xcodebuild` (here and above) fails with "requires Xcode" while `xcode-select` points at the Command Line Tools; prefix it with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` instead of switching the system-wide setting.

It is not part of the SwiftPM package. Place new tests in `SoundsRightTests/`.

## Architecture

Single-target app with a `@main` SwiftUI entry point (`SoundsRightApp`) that lives entirely in the menu bar (`MenuBarExtra`). Core state is centralized in `AppState` (an `@MainActor ObservableObject`). Multi-step flows are modeled as single enums rather than flags beside one another: `AppState.lookup` (`LookupState`: idle, loading, translated, dictionary with its definitions-translating flag, failed), `AppState.ttsState` (`TTSPlaybackState`, whose `.playing`/`.paused` cases carry the `PlaybackSource`: audio with its loop mode, or the fallback utterance generation; every case but `.idle` also carries the `PlaybackSubject`, `.lookup` or `.oneShot(text)` for a Collection row, review card or the voice preview, so a rate change restarts the text that is actually playing (and drops paused or finished audio synthesized at the old rate, per `rateChangeResponse`) and each surface renders only its own subject through `filtered(to:)`, the panel and HUD via `lookupPlayback`), and `DictationController.phase` (`DictationPhase`, including `.starting` while permissions are checked before the microphone opens). Add a case or a payload when a flow gains a state; a new Bool next to one of these enums reintroduces the combinations they exist to rule out. Views read derived accessors (`translation`, `isUsingFallbackVoice`, ...) instead of writing state.

Key data flow: on hotkey press, `SelectionReader` captures the current selection by synthesizing ⌘C and reading the pasteboard (requires Accessibility permission; input is truncated to `maxInputLength` with a `wasTruncated` flag surfaced in the UI; the user's previous clipboard contents are restored afterwards, and the ⌘C keycode is resolved against the active keyboard layout). Failed activations always produce visible feedback (a cursor-anchored toast via `AppState.showToast`, or the Accessibility alert). Esc is a single global `KeyboardShortcuts` name (`.cancel`) shared by dictation and speech: the library registers hotkeys per key combination, not per name, so a second Esc name would fire alongside the first and be unregistered with it. `ShortcutManager.setEscapeClaimed(_:by:)` tracks the owners and enables Esc only while one holds it; `AppState.updateSpeechEscapeClaim` holds it while lookup speech is loading/playing *and* the panel or HUD is visible, so a stale `ttsState` can never leave Esc swallowed system-wide, and a Collection row playing behind a pinned panel leaves Esc alone. Closing the panel or HUD likewise stops only lookup playback (`stopLookupPlayback`). Successful lookups are also recorded in `RecentLookupStore` (JSON-persisted, surfaced in the menu bar dropdown). Then:

- **Single word** -> `SystemDictionary` (the dictionary built into macOS, parsed from its one-line text form, first senses only) plus American IPA from the voice's own lexicon, raced against a plain Apple Translation of the word so words the dictionary lacks still get an answer (the richer dictionary result supersedes the translation in the UI when it lands); the definitions are then translated to Chinese in one batched `translations(from:)` call
- **Multiple words** -> Apple Translation, en -> zh-Hans

Lookups are on-device: selected text never leaves the Mac. The only network use in the app is downloading models.

Apple Translation runs in a single resident session for both paths (same en → zh-Hans pair): `TranslationSessionModifier` on `TranslationView` keeps its `.translationTask` closure looping over `AppState.beginTranslationWorkStream()`, so the session — and its loaded language models — survives across lookups, and the panel's `NSHostingController` is created once and reused for the same reason. Work is handed to the live loop through the stream's continuation, or parked in `pendingTranslationWork` and re-armed via `translationWorkTrigger` + configuration invalidation when no loop is running. Translation errors finish the stream so the next lookup starts a fresh session. Completed sentence translations and fully-translated dictionary entries are kept in in-memory LRU caches (`AppConstants.lookupCacheMaxEntries`), so repeat lookups render instantly; per-lookup latency is logged by `AppState.logLookupLatency`.

Either path feeds TTS synthesis -> audio playback. Results can be saved to Collections, persisted as JSON in `~/Library/Application Support/SoundsRight/`.

### TTS Fallback Chain

`TTSManager` (an actor) tries providers in order:
1. **AudioCache** -- two-tier LRU: in-memory (`audioCacheMaxEntries`) backed by `.srtts` files in `~/Library/Application Support/SoundsRight/SpeechCache/` (SHA-256 of text|voice|rate, `audioCacheDiskMaxBytes` cap, oldest-modification-first eviction). Cached entries carry word timings, so replays still drive read-along highlighting. The disk format is a small binary container (`SynthesizedAudio.encodedForDisk`), deliberately *not* `Codable` — JSON base64s the audio payload, inflating the file by a third and putting a transform over every byte on the path whose purpose is to return instantly. The running byte total is tracked in-actor so a write only enumerates the directory when the size cap is actually at risk, and an unreadable entry counts as a miss and is swept. `AudioCache/`, the folder of the former online voice, is deleted at launch
2. **KokoroTTSService** -- Kokoro-82M on Core ML through FluidAudio, in the `SoundsRightVoice` helper process (voices: `bella`, the default, and `michael`; stored in `@AppStorage("ttsVoice")`). See below
3. **FallbackTTSService** -- macOS `AVSpeechSynthesizer` with `en-US` voice (no audio data returned, plays directly). `.fallbackUsed(generation)` means speech *started*; completion arrives via the handler registered with `TTSManager.setFallbackFinishedHandler`, tagged with the utterance generation so stale events are ignored. Pause/resume/stop are supported through `TTSManager`; loop and replay are not (no audio data)

`TTSResult.failed` is returned when Kokoro fails and fallback speech cannot start; callers must handle all three cases.

### The Voice Helper

Kokoro lives in its own process because Core ML keeps a couple of hundred megabytes after its models are unloaded; only exiting returns them. `KokoroTTSService` starts the helper for the first request, talks to it in JSON lines over stdin/stdout (`VoiceHelperProtocol`), and closes its stdin after `voiceIdleTimeout` without a lookup, which is its cue to exit. If the app dies the pipe closes too, so a helper cannot be orphaned. A timed-out request does not end the helper, because the first load by a new helper build or on a new macOS build takes about ten seconds; `VoiceModelController.prepareIfNeeded` takes that load at launch, once per build. Only a helper that stays silent for `voiceStuckTimeout` more is replaced.

The model (about 160 MB) is in `~/Library/Application Support/SoundsRight/Voice/`, complete once `VoiceModelStore.installedMarkerName` exists. macOS keeps a device-specific compilation in `~/Library/Caches/SoundsRightVoice` (about 220 MB, 600 MB once a long text has been read; it does not grow past that). Settings → Playback → Storage shows the total and removes both; the helper deletes compilations left by earlier macOS builds.

The route is `.aneTailCpu` without the folded generator: near-identical audio to the default at a third of the disk and a quarter of the memory.

Pronunciation is decided before synthesis, by swapping words for placeholder spellings that the helper registers in Kokoro's custom lexicon: `HeteronymResolver` (app side, `NLTagger`) picks the verb or noun form of words such as "record", and `FunctionWords` (helper side) picks the weak forms of "the", "a" and "to" from the next sound. Placeholders keep the token count, which word highlighting relies on. "read" and "lead" are not covered: the tagger cannot tell their forms apart. `IPAFormatter` turns the same phonemes into dictionary-style IPA, so what is shown is what is spoken.

### Dictation

⌃\` records from the microphone and pastes the transcript at the caret; ⌃⇧\` does the same and additionally writes the audio to disk. Esc discards an in-flight dictation (`ShortcutManager.setEscapeClaimed(_:by: .dictation)` claims Esc only while recording, so it keeps its normal meaning otherwise). One hotkey serves both gestures: holding it past `dictationHoldThreshold` is push-to-talk, a quicker tap latches recording until the shortcut is pressed again.

`DictationController` (`@MainActor`) owns the flow; it is deliberately outside `AppState`, which is already the largest type in the app and shares nothing with dictation but the toast surface. `DictationRecorder` captures through an input-only Audio Queue (`AudioQueueNewInputWithDispatchQueue`), which converts to mono 16 kHz Float32 itself, into memory held by a lock-guarded `SampleSink`. Not `AVAudioEngine`: on macOS its input node runs on an aggregate of the default input *and* output devices, and with a Bluetooth headset (both sides are the same device) opening the mic switches it to the hands-free profile, the engine stops on the format change, and any restart starts the output again, flipping the headset back to A2DP — no buffer ever arrives. It builds a fresh queue for every recording and checks CoreAudio's default input device first, so a microphone connected after launch is picked up; each recording logs the device's transport and rate, and when the first audio arrived. A recording that runs `dictationNoAudioTimeout` with no audio fails as `noAudioCaptured` rather than "too short". The tap-versus-hold decision times the key release with `CGEventSource.secondsSinceLastEventType`, not when the key-up is handled, because opening a Bluetooth mic can keep the main actor busy past the hold threshold.

**Recordings are not saved by default.** Samples live in memory for one transcription and are then dropped; `DictationRecordingStore` writes a WAV plus a JSON sidecar to `~/Library/Application Support/SoundsRight/Dictation/` only when ⌃⇧\` fired. A saved recording is kept even if transcription failed.

`DictationManager` (an actor) routes the clip, mirroring the shape of `TTSManager`:

1. **WhisperKit** — Whisper large-v3-turbo via Core ML, downloaded from `argmaxinc/whisperkit-coreml` on first use (632 MB default). The only engine that keeps English words intact inside a Chinese sentence.
2. **AppleSpeechTranscriber** — `SpeechAnalyzer`/`SpeechTranscriber` on macOS 26+, `SFSpeechRecognizer` below. No download, so it transcribes clips recorded while the Whisper model is still installing, and catches any Whisper failure.

A clip that falls back carries the reason on its transcript (`WhisperFallback`: downloading, loading, unavailable, or a failed transcription), recorded when the manager falls back, so the toast names the cause that applied then. The warmup slot (`whisperWarmupTask`) clears when an attempt ends, success or failure, so Settings → Retry and later warmups can try again; clips themselves do not retry a failed model, so one that can never load is not reloaded on every dictation. A model that disappears between the readiness check and the clip (`modelUnavailable` from Whisper) is reported by its status, not as a failed clip. The manager takes its engines as `WhisperTranscribing` / `DictationTranscribing`, so `DictationManagerTests` drives it with stubs instead of a real model.

Clips are rejected before either engine sees them when they fall under `dictationMinDuration` or `dictationSilencePeakThreshold` — Whisper invents a fluent sentence out of room tone.

**Only two languages exist here (Mandarin and English), and both engines exploit that:**

- `WhisperKitTranscriber.resolveLanguage` runs Whisper's language detection, then reads *only* the `zh`/`yue`/`cmn` and `en` probabilities off the posterior. Whisper's unconstrained 99-way guess regularly lands on Japanese, Korean or Cantonese for Mandarin, and it then transcribes in that wrong language; clamping removes the whole failure class for one encoder pass. A near-tie (within `dictationLanguageConfidenceMargin`) resolves to Mandarin, because Whisper keeps embedded English verbatim inside a Chinese transcription but renders Chinese as pinyin under `en`.
- `AppleSpeechTranscriber` runs zh-CN and en-US concurrently over the same clip and keeps the better hypothesis (`bestHypothesis`). This is only affordable because the candidate set is two. Script purity cannot decide it — each recognizer emits its own script regardless of what it understood — so the score is carried by output *rate* plausibility (≈4 Han chars/sec, ≈2.5 English words/sec), adjusted by engine confidence and a purity sanity-check.

`DictationTextCleaner` normalizes every transcript: it strips non-speech annotations (`(music)`, `[BLANK_AUDIO]`, `♪`), and for Mandarin converts Traditional to Simplified via ICU's `Hant-Hans` transform and removes the spaces Whisper leaves between Han characters, while keeping the spaces around embedded Latin words.

`TextInserter` pastes at the caret: pasteboard snapshot → set text → synthesized ⌘V (keycode resolved against the active layout by `KeyboardLayout`, shared with `SelectionReader`) → restore after `dictationClipboardRestoreDelay`, and only if the change count still matches. Without the Accessibility grant it degrades to leaving the text on the clipboard and says so. Nothing can tell whether the ⌘V actually landed, so the last `recentDictationsMaxEntries` transcripts are kept on `DictationController.recentTranscripts` and listed in the menu bar (click to copy) as the recovery path — in memory only, never on disk. Pressing the hotkey while a clip is still transcribing is refused with a toast: starting a new activation would make the in-flight transcription discard its text. `CaretLocator` anchors the HUD at the caret via the Accessibility API, falling back to the pointer.

## Project Structure

```
SoundsRight/
  App/           -- AppState, SoundsRightApp entry point
  Features/
    Translation/ -- macOS dictionary lookup and translation/dictionary models
                    (Apple Translation calls live in UI/TranslationView's
                    .translationTask modifiers)
    TTS/         -- TTSManager, KokoroTTSService (helper client), fallback
                    voice, VoiceModelController, pronunciation choice and IPA
    Dictation/   -- DictationController (flow owner), DictationManager (engine
                    chain), WhisperKitTranscriber, AppleSpeechTranscriber,
                    DictationRecorder, DictationRecordingStore, models
    Audio/       -- AudioPlayer
    Shortcuts/   -- Global activation triggers: keyboard shortcuts and the
                    hover-selection monitor
    Collection/  -- Saved-items store and models (JSON persistence)
    History/     -- RecentLookupStore (automatic recents, JSON-persisted,
                    surfaced in the menu bar)
  UI/            -- SwiftUI views (TranslationView, MenuBarView, SettingsView,
                    DictationSettingsTab, FloatingPanel, PlaybackControls,
                    SoundOnlyHUD, DictationHUD, ToastView, WelcomeView,
                    CollectionWindowView, ReviewSessionView,
                    DictionaryDetailView)
  Utilities/     -- Constants, AudioCache, LRUCache, SelectionReader,
                    TextInserter, KeyboardLayout, CaretLocator
  Resources/     -- Assets.xcassets (app + menu bar icons); Info.plist and
                    SoundsRight.entitlements live at SoundsRight/ root
SoundsRightVoice/ -- the Kokoro helper process (two files are symlinks into
                     SoundsRight/Features/TTS)
SoundsRightTests/ -- XCTest: smoke test, pronunciation, voice helper lifecycle, dictation logic, audio cache disk format,
                     playback state
Scripts/         -- build-app.sh (SwiftPM app-bundle build, no developer
                    account); setup-signing.sh (one-time self-signed identity
                    so rebuilds keep the Accessibility grant);
                    generate-icons.swift (renders icon PNGs from code)
Vendor/          -- vendored KeyboardShortcuts (see Build & Run)
docs/            -- design specs
```

## Code Style

- Mark actors and `@MainActor` classes explicitly. Use `actor` for service types that manage mutable state across async boundaries.
- Use structured concurrency (`async let`, `TaskGroup`) over callbacks or Combine.
- Group code with `// MARK: -` sections in the order: Published State, Services, Lifecycle, Core Actions, then helpers.
- Errors: define domain-specific error enums conforming to `LocalizedError` inside their owning type.
- Logging: use `os.Logger` with subsystem `"com.soundsright.desktop"` and a per-type category.
- Keep constants in `AppConstants` enum (no stored instances).
- Prefer `guard let` for early exits; prefer `switch` exhaustiveness over default cases.

## Concurrency

Strict concurrency is enabled (`SWIFT_STRICT_CONCURRENCY: complete`). All new code must compile without concurrency warnings. `AppState`, `DictationController` and `VoiceModelController` are `@MainActor`; `TTSManager`, `KokoroTTSService`, `DictationManager`, `WhisperKitTranscriber` and `AppleSpeechTranscriber` are `actor` types. `FallbackTTSService` and `AudioPlayer` are `@MainActor` NSObject subclasses (they must conform to AVFoundation delegate protocols, which actors cannot); their `nonisolated` delegate callbacks hop back onto the main actor before touching state.

Patterns worth knowing before touching dictation:

- The Audio Queue callback runs on the recorder's own serial dispatch queue and must re-enqueue its buffer before returning, so it cannot await: `DictationRecorder` writes into a lock-guarded `SampleSink: @unchecked Sendable` rather than an actor. That `@unchecked` is deliberate, not an escape hatch. The callback is built in a `nonisolated static` function so it never inherits main-actor isolation, and `teardown()` drains the capture queue between stopping and disposing the Audio Queue.
- `WhisperKit` is a non-Sendable class. It is stored inside `WhisperKitTranscriber` and never crosses out: the shared load task is `Task<Void, Never>` and hands the pipeline over through the actor's own `pipe` property. `@preconcurrency import WhisperKit` covers the rest.
- Reading `AttributedString` attributes uses the type subscript (`run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self]`), not dynamic member lookup — the key-path form captures a non-Sendable `KeyPath` and warns.

## Dependencies

- **KeyboardShortcuts** (SPM) -- global hotkey registration. Xcode builds resolve it from GitHub (`project.yml`); SwiftPM builds use the vendored copy in `Vendor/`.
- **WhisperKit** (SPM, `argmaxinc/WhisperKit` from 0.18.0) -- pure-Swift Core ML runtime for Whisper. Chosen over whisper.cpp (OpenSuperWhisper's engine) because it needs no C++ toolchain, CMake submodule or Metal compiler, and therefore leaves the SwiftPM build path intact. Models are downloaded at runtime, so nothing is vendored.

- **FluidAudio** (SPM, exactly 0.18.8) -- Kokoro on Core ML, linked only into `SoundsRightVoice`. The installed model's layout is tied to the version.

## When Making Changes

- After adding or removing Swift files, run `xcodegen generate` to regenerate the Xcode project. The SwiftPM build picks up new files automatically (sources are globbed from `SoundsRight/`).
- Keep `AppConstants` as the single source of truth for URLs, limits, and keys.
- If modifying the TTS fallback chain, preserve the cache-first lookup and the Kokoro -> AVSpeech ordering, and keep it on-device.
- This app is always running in the menu bar, so recurring work has to stop when it has nothing to do. Read-along tracking polls at 16 Hz only while audio is actually advancing — `pauseTTS` suspends the task and `resumeTTS` restarts it without clearing the highlight. `AudioPlayer` is deliberately not an `ObservableObject` for the same reason: anything it published would need a timer to feed it. Progress-style callbacks that fire per chunk (the Whisper model download) are throttled to the granularity the UI actually renders before reaching the main actor.
- If modifying dictation, preserve three invariants: audio never touches disk unless the save shortcut fired; silent and too-short clips are rejected before any engine runs (Whisper hallucinates on room tone); and language detection stays clamped to Mandarin/English rather than trusting an engine's open-set guess.
- New UI views go in `UI/`; new feature domains get their own subdirectory under `Features/`.
- `project.yml` resolves KeyboardShortcuts as `from: "2.0.0"` (floating), so Xcode may pick up a newer 2.x than the vendored 2.4.0 on its own. Either pin an exact version in `project.yml`, or re-vendor `Vendor/KeyboardShortcuts` whenever the resolved version changes.
- Icons are code-generated: edit `Scripts/generate-icons.swift` and run `swift Scripts/generate-icons.swift` from the repo root, then commit the regenerated PNGs. Xcode builds compile them from `Assets.xcassets` (`ASSETCATALOG_COMPILER_APPICON_NAME`). `swift build` does not compile asset catalogs, so `build-app.sh` packs the same PNGs by hand: App Icon → `.icns` via `iconutil`, menu bar → `MenuBarIcon{,@2x}.png` in `Contents/Resources`. The status-item label loads that image via `NSImage(named:)` + `Image(nsImage:)` (with `isTemplate` and an 18pt size), not SwiftUI's `Image("MenuBarIcon")` — the string form only resolves asset-catalog names, so using it after a successful `NSImage` check left a blank menu bar icon on the SwiftPM path. The SF Symbol fallback only fires if both paths omit the icon.
