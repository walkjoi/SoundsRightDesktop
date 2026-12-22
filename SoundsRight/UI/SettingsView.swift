import SwiftUI
import KeyboardShortcuts
import ServiceManagement
import os

struct SettingsView: View {
    @ObservedObject var appState: AppState
    @State private var selectedTab = 0

    var body: some View {
        VStack(spacing: 0) {
            // Custom tab bar
            HStack(spacing: 0) {
                SettingsTab(title: "General", icon: "gear", isSelected: selectedTab == 0) {
                    selectedTab = 0
                }
                SettingsTab(title: "Playback", icon: "speaker.wave.2", isSelected: selectedTab == 1) {
                    selectedTab = 1
                }
                SettingsTab(title: "Dictation", icon: "mic", isSelected: selectedTab == 2) {
                    selectedTab = 2
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            // Content
            Group {
                ScrollView(.vertical, showsIndicators: false) {
                    switch selectedTab {
                    case 0:
                        GeneralSettingsTab(appState: appState)
                    case 1:
                        PlaybackSettingsTab(appState: appState)
                    default:
                        DictationSettingsTab(controller: appState.dictationController)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 440, height: 460)
        .background(.background)
    }
}

private struct SettingsTab: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

struct GeneralSettingsTab: View {
    @ObservedObject var appState: AppState
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginMessage: String?

    /// View-local for the same reason as the Playback tab's voice picker: the
    /// AppKit-bridged picker writes during the view-update pass, and writing an
    /// @AppStorage through AppState would publish mid-update. Same UserDefaults
    /// key, so AppState.activationTrigger still reads the value live.
    @AppStorage("activationTrigger") private var activationTriggerRaw: String = ActivationTrigger.shortcut.rawValue

    private var selectedTrigger: ActivationTrigger {
        ActivationTrigger(rawValue: activationTriggerRaw) ?? .shortcut
    }

    private static let logger = Logger(subsystem: "com.soundsright.desktop", category: "SettingsView")

    private static let approvalNeededMessage =
        "Approval needed: enable SoundsRight in System Settings → General → Login Items."

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Keyboard Shortcuts") {
                SettingsRow(label: "Translation") {
                    KeyboardShortcuts.Recorder(for: .translateClipboard)
                }
                SettingsRow(label: "Sound Only") {
                    KeyboardShortcuts.Recorder(for: .soundOnlyClipboard)
                }
            }

            SettingsSection(title: "Activation") {
                SettingsRow(label: "Trigger") {
                    Picker("", selection: $activationTriggerRaw) {
                        ForEach(ActivationTrigger.allCases) { trigger in
                            Text(trigger.displayName).tag(trigger.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 210)
                    .onChange(of: activationTriggerRaw) {
                        appState.applyActivationTrigger()
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(selectedTrigger.settingsNote)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }

            SettingsSection(title: "Preferences") {
                SettingsRow(label: "Auto-play pronunciation") {
                    Toggle("", isOn: $appState.autoPlay)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                SettingsRow(label: "Launch at Login") {
                    Toggle("", isOn: $launchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .onChange(of: launchAtLogin) { _, newValue in
                            applyLaunchAtLogin(newValue)
                        }
                }

                if let launchAtLoginMessage {
                    Text(launchAtLoginMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                }
            }

            SettingsSection(title: "Help") {
                SettingsRow(label: "Welcome guide") {
                    Button("Show") {
                        appState.showWelcomeWindow()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(.top, 8)
        // The settings window's hosting view is cached across opens, so .onAppear fires
        // only once; re-sync with the system state whenever the window becomes key.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            // Only this window coming back can follow a change made in System
            // Settings. The translation panel becomes key on every lookup, and
            // the status read is an IPC call.
            guard (notification.object as? NSWindow)?.contentView is NSHostingView<SettingsView> else { return }
            syncLaunchAtLogin()
        }
    }

    /// Re-reads the login item's status, which changes behind the app's back
    /// in System Settings. Approving it there resolves the approval note, so
    /// the note is cleared with the toggle rather than outliving it; an error
    /// from a failed call stays while the toggle is still off, since nothing
    /// newer explains why.
    private func syncLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        let approvalResolved = launchAtLoginMessage == Self.approvalNeededMessage
            && status != .requiresApproval
        if status == .enabled || approvalResolved {
            launchAtLoginMessage = nil
        }
    }

    /// Derives the toggle from `SMAppService.mainApp.status` after every change, so the UI
    /// stays truthful and a failed call cannot oscillate the onChange handler.
    private func applyLaunchAtLogin(_ enabled: Bool) {
        let currentlyEnabled = SMAppService.mainApp.status == .enabled
        guard enabled != currentlyEnabled else { return }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginMessage = nil
        } catch {
            Self.logger.error("Launch at Login change failed: \(error.localizedDescription)")
            launchAtLoginMessage = error.localizedDescription
        }

        if SMAppService.mainApp.status == .requiresApproval {
            launchAtLoginMessage = Self.approvalNeededMessage
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

struct PlaybackSettingsTab: View {
    @ObservedObject var appState: AppState

    /// Deliberately view-local rather than bound through AppState: AppKit-bridged
    /// pickers write their binding during the view-update pass, and an @AppStorage
    /// accessed via an ObservableObject fires objectWillChange on write — which
    /// mid-update logs "Publishing changes from within view updates is not allowed".
    /// Same UserDefaults key, so AppState.ttsVoice still reads the value live.
    @AppStorage("ttsVoice") private var ttsVoiceRaw: String = AppConstants.defaultVoice.rawValue

    private let defaultColumns = [
        GridItem(.adaptive(minimum: 88, maximum: 120), spacing: 8, alignment: .leading)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Playback") {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Speed Preferences")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)

                            Text("Choose the default speed, then decide which speeds appear when you cycle during playback.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer()

                        Button("Reset") {
                            appState.resetPlaybackRateOptions()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Default Speed")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: defaultColumns, alignment: .leading, spacing: 8) {
                            ForEach(appState.availablePlaybackRates) { rate in
                                DefaultSpeedChip(
                                    rate: rate,
                                    isSelected: appState.playbackRate == rate,
                                    onSelect: { appState.setPlaybackRate(rate) }
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Included When Cycling")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)

                        VStack(spacing: 8) {
                            ForEach(PlaybackRate.allCases) { rate in
                                SpeedOptionRow(
                                    rate: rate,
                                    isEnabled: appState.isPlaybackRateEnabled(rate),
                                    isSelected: appState.playbackRate == rate,
                                    canDisable: canDisable(rate),
                                    onToggle: { toggleRate(rate) },
                                    onSelectDefault: { selectRate(rate) }
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Cycle range: 0.5x to 1.5x")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.tertiary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
            }

            SettingsSection(title: "Voice") {
                SettingsRow(label: "Speaking voice") {
                    Picker("", selection: $ttsVoiceRaw) {
                        ForEach(TTSVoice.allCases) { voice in
                            Text(voice.displayName).tag(voice.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 160)
                }

                SettingsRow(label: "Preview voice") {
                    Button {
                        appState.previewVoice()
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.12))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(appState.ttsState.isPlayingOrLoading)
                }
            }

            SpeechStorageSection(voiceModel: appState.voiceModel)
        }
        .padding(.top, 8)
    }

    private func selectRate(_ rate: PlaybackRate) {
        var updatedRates = appState.availablePlaybackRates

        if !updatedRates.contains(rate) {
            updatedRates.append(rate)
            appState.setPlaybackRateOptions(updatedRates)
        }

        appState.setPlaybackRate(rate)
    }

    private func toggleRate(_ rate: PlaybackRate) {
        var updatedRates = appState.availablePlaybackRates

        if let index = updatedRates.firstIndex(of: rate) {
            guard !isOnlyEnabledRate(rate) else { return }
            updatedRates.remove(at: index)
        } else {
            updatedRates.append(rate)
        }

        appState.setPlaybackRateOptions(updatedRates)
    }

    private func isOnlyEnabledRate(_ rate: PlaybackRate) -> Bool {
        appState.availablePlaybackRates.count == 1 && appState.isPlaybackRateEnabled(rate)
    }

    private func canDisable(_ rate: PlaybackRate) -> Bool {
        appState.isPlaybackRateEnabled(rate) && !isOnlyEnabledRate(rate)
    }
}

/// The disk space speech takes, and the ways to get it back.
private struct SpeechStorageSection: View {
    @ObservedObject var voiceModel: VoiceModelController

    var body: some View {
        SettingsSection(title: "Storage") {
            SettingsRow(label: "Voice (runs on this Mac)") {
                HStack(spacing: 10) {
                    voiceStatus
                }
            }

            SettingsRow(label: "Saved speech") {
                HStack(spacing: 10) {
                    size(voiceModel.cachedAudioBytes)
                    action("Show in Finder") { voiceModel.revealCachedAudio() }
                        .disabled((voiceModel.cachedAudioBytes ?? 0) == 0)
                    action("Clear") { await voiceModel.clearCachedAudio() }
                        .disabled((voiceModel.cachedAudioBytes ?? 0) == 0)
                }
            }

            Text("Saved speech makes repeat lookups instant and is trimmed on its own. Without the voice, the built-in macOS voice reads aloud.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
        }
        .task { await voiceModel.refreshSizes() }
    }

    @ViewBuilder
    private var voiceStatus: some View {
        switch voiceModel.status {
        case .notInstalled:
            action("Download (about 170 MB)") { await voiceModel.install() }
        case .installing:
            ProgressView().controlSize(.small).scaleEffect(0.7)
            Text("Downloading…")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            action("Cancel") { await voiceModel.remove() }
        case .ready:
            size(voiceModel.modelBytes)
            action("Show in Finder") { voiceModel.revealVoice() }
            action("Remove") { await voiceModel.remove() }
        case .removing:
            ProgressView().controlSize(.small).scaleEffect(0.7)
        case .failed(let message):
            Text("Couldn't finish")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help(message)
            action("Retry") { await voiceModel.install() }
        }
    }

    private func size(_ bytes: Int?) -> some View {
        Text(bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "…")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private func action(_ title: String, perform: @escaping @MainActor () async -> Void) -> some View {
        Button(title) { Task { await perform() } }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.accentColor)
    }
}

private struct DefaultSpeedChip: View {
    let rate: PlaybackRate
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            Text(rate.displayLabel)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(backgroundStyle, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(borderStyle, lineWidth: isSelected ? 1.4 : 1)
                )
        }
        .buttonStyle(.plain)
        .help("Set \(rate.displayLabel) as the default speed")
    }

    private var backgroundStyle: Color {
        isSelected ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.001)
    }

    private var borderStyle: Color {
        isSelected ? .accentColor : Color.primary.opacity(0.10)
    }
}

private struct SpeedOptionRow: View {
    let rate: PlaybackRate
    let isEnabled: Bool
    let isSelected: Bool
    let canDisable: Bool
    let onToggle: () -> Void
    let onSelectDefault: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                HStack(spacing: 10) {
                    Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)

                    Text(rate.displayLabel)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isEnabled ? Color.primary : Color.secondary)

                    if isSelected {
                        Text("Default")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                }
            }
            .buttonStyle(.plain)
            .help(isEnabled ? "Remove \(rate.displayLabel) from cycling" : "Include \(rate.displayLabel) when cycling")

            Spacer()

            if isEnabled && !isSelected {
                Button("Make Default") {
                    onSelectDefault()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.10), in: Capsule())
            }

            if !canDisable {
                Text("Required")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.20) : Color.clear, lineWidth: 1)
        )
    }
}

/// Shared by every settings tab, including `DictationSettingsTab` in its own file.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 2)

            VStack(spacing: 0) {
                content
            }
            .padding(.horizontal, 16)
        }
    }
}

struct SettingsRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            Spacer()
            control
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.bottom, 4)
    }
}

struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView(appState: AppState())
    }
}
