import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import DictationCore
import SwiftUI

@MainActor
struct OnboardingAudioView: View {
    @ObservedObject private var controller: SettingsWindowController
    private let previewEnvelope: OnboardingCaptureEnvelope?
    private let onRetry: () -> Void
    private let onCancelPreview: () -> Void
    private let onBack: () -> Void
    private let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var initialized = false
    @State private var enginesExpanded = false
    @State private var requestedModelName: String?
    @State private var previousDownloadError: String?
    @State private var didAttemptPreview = false
    @State private var lastProcessedSeq: UInt64?
    @State private var bars = Array(repeating: 0.0, count: 24)
    @State private var listening = false
    @State private var transcribing = false
    @State private var committed = ""
    @State private var volatile = ""
    @State private var previewMessage: String?

    init(
        controller: SettingsWindowController,
        previewEnvelope: OnboardingCaptureEnvelope?,
        onRetry: @escaping () -> Void,
        onCancelPreview: @escaping () -> Void,
        onBack: @escaping () -> Void,
        onContinue: @escaping () -> Void
    ) {
        self.controller = controller
        self.previewEnvelope = previewEnvelope
        self.onRetry = onRetry
        self.onCancelPreview = onCancelPreview
        self.onBack = onBack
        self.onContinue = onContinue
    }

    private var isTahoeOrLater: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    private var appleAvailable: Bool {
        isTahoeOrLater && SpeechAnalyzerEngine.status().isAvailable
    }

    private var modelName: String { requestedModelName ?? controller.activeModelName }

    private var hasSelectedModel: Bool {
        ModelCatalog.isInstalled(name: modelName, modelsDir: controller.modelsDir)
    }

    private var engineReady: Bool {
        guard !controller.isPreparingEngine else { return false }
        if controller.speechEngine == .whisperCpp {
            return modelName == controller.activeModelName
                && controller.isSelectedWhisperModelReady
                && controller.hasReadyLocalSetup().hasExecutable
        }
        return controller.engineStatus.isReady
    }

    private var canPreview: Bool { micStatus == .authorized && engineReady }

    private var isPassedForCurrentEngine: Bool {
        controller.passedAudioPreviewEngine == controller.speechEngine
            && !controller.passedAudioPreviewTranscript.isEmpty
            && canPreview
    }

    private var canContinue: Bool {
        isPassedForCurrentEngine && !listening && !transcribing
    }

    var body: some View {
        setupScreen(
            onBack: onBack, onContinue: onContinue, stepSatisfied: canContinue,
            hasCompletedOnboarding: controller.defaults.bool(forKey: "hasCompletedOnboarding")
        ) { _ in
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Audio")
                        .font(.system(size: 26, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Allow microphone access and confirm live transcription.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 4)

                engineCard
                microphoneCard
            }
            .padding(.top, 28)
        }
        .onAppear {
            if !initialized {
                initialized = true
                if appleAvailable, controller.isEnginePreferencePristine, controller.speechEngine != .speechAnalyzer {
                    changeEngine(.speechAnalyzer)
                }
                enginesExpanded = !engineReady
            }
            refreshMicrophone()
            processPreviewEvent()
            if isPassedForCurrentEngine && !listening && !transcribing {
                committed = controller.passedAudioPreviewTranscript
                didAttemptPreview = true
            } else {
                startPreviewIfReady()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMicrophone()
        }
        .onChange(of: canPreview) { _, ready in
            if ready {
                if isPassedForCurrentEngine && !listening && !transcribing {
                    committed = controller.passedAudioPreviewTranscript
                    didAttemptPreview = true
                } else {
                    startPreviewIfReady()
                }
            }
        }
        .onChange(of: previewEnvelope?.seq) { _, _ in processPreviewEvent() }
        .onChange(of: controller.speechEngine) { _, _ in
            if !isPassedForCurrentEngine {
                didAttemptPreview = false
                resetPreview()
                startPreviewIfReady()
            }
        }
        .onChange(of: controller.activeModelName) { _, name in
            if requestedModelName == name { requestedModelName = nil }
            startPreviewIfReady()
        }
    }

    private var engineCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isTahoeOrLater {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Upgrade to macOS 26 Tahoe for SpeechAnalyzer").fontWeight(.semibold)
                        Text("Use a local fallback engine below on older macOS versions.")
                    }
                } icon: {
                    Image(systemName: "apple.logo").font(.system(size: 20))
                }
                .font(.system(size: 12.5))
                .foregroundStyle(setupBlueInk(colorScheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(setupBlueFill(colorScheme), in: RoundedRectangle(cornerRadius: 11))
            } else {
                HStack(spacing: 12) {
                    Image(systemName: engineIcon)
                        .frame(width: 32, height: 32)
                        .background(setupInset(colorScheme), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    HStack(spacing: 8) {
                        Text("Speech engine:").foregroundStyle(.secondary)
                        Text(controller.speechEngine.displayName).fontWeight(.semibold)
                        if controller.speechEngine == .speechAnalyzer && appleAvailable {
                            Text("Recommended")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(setupInset(colorScheme), in: Capsule())
                        }
                    }
                    .font(.system(size: 13.5))
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button(enginesExpanded ? "Hide" : "Change…") { enginesExpanded.toggle() }
                        .buttonStyle(.link)
                        .font(.system(size: 12.5))
                        .accessibilityValue(enginesExpanded ? "Expanded" : "Collapsed")
                }
            }

            if enginesExpanded || !isTahoeOrLater {
                engineChoice(.speechAnalyzer, detail: "Fastest native on-device streaming on macOS 26 Tahoe", available: appleAvailable)
                engineChoice(.whisperCpp, detail: "Local .bin model with streaming transcription")
                if controller.speechEngine == .whisperCpp {
                    whisperModels.padding(.leading, 24)
                }
                engineChoice(.parakeet, detail: ParakeetEngine.status().isAvailable
                             ? "Apple Silicon batch transcription · ~480 MB"
                             : ParakeetEngine.status().summary,
                             available: ParakeetEngine.status().isAvailable)
            }

            if controller.speechEngine == .whisperCpp {
                if !controller.hasReadyLocalSetup().hasExecutable {
                    Label("Install whisper-cli or whisper-server.", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let downloading = controller.downloadingModelName {
                    whisperDownload(downloading)
                } else if !hasSelectedModel && !enginesExpanded && isTahoeOrLater {
                    Label("Download the selected Whisper model.", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let error = controller.downloadError, error != previousDownloadError {
                    setupError(error)
                }
            }
            if controller.isPreparingEngine {
                ProgressView("Preparing \(controller.speechEngine.displayName)…")
                    .controlSize(.small)
            } else if controller.speechEngine != .whisperCpp, controller.engineStatus.isAvailable,
                      (!engineReady || controller.enginePrepareError != nil) {
                Button("Download / Prepare", action: controller.prepareSelectedEngine)
            }
            if let error = controller.enginePrepareError {
                setupError(error)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .setupCard()
    }

    private var engineIcon: String {
        switch controller.speechEngine {
        case .speechAnalyzer: return "apple.logo"
        case .whisperCpp: return "waveform"
        case .parakeet: return "bird"
        }
    }

    private func engineChoice(_ engine: SpeechEngine, detail: String, available: Bool = true) -> some View {
        let selected = controller.speechEngine == engine
        return VStack(alignment: .leading, spacing: 5) {
            Divider()
            Button {
                changeEngine(engine)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(engine.displayName).font(.system(size: 13, weight: .semibold))
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .disabled(!available || controller.isPreparingEngine)
        }
    }

    private var whisperModels: some View {
        let model = ModelCatalog.builtIn.first { $0.name == modelName }
        return VStack(alignment: .leading, spacing: 7) {
            Picker("Whisper model", selection: Binding(get: { modelName }, set: { changeModel($0) })) {
                ForEach(ModelCatalog.builtIn, id: \.name) { model in
                    Text("\(model.displayName) · \(model.sizeLabel)").tag(model.name)
                }
                if model == nil {
                    Text(modelName).tag(modelName)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Whisper model")
            .disabled(controller.downloadingModelName != nil)
            if let model {
                Text(model.summary).font(.caption).foregroundStyle(.secondary)
            }
            if let model, !hasSelectedModel, controller.downloadingModelName == nil {
                Button("Download Model") {
                    previousDownloadError = nil
                    controller.download(model)
                }
            }
        }
    }

    private func whisperDownload(_ name: String) -> some View {
        let progress = controller.downloadProgress.isFinite ? min(max(controller.downloadProgress, 0), 1) : 0
        let displayName = ModelCatalog.builtIn.first { $0.name == name }?.displayName ?? name
        return HStack(alignment: .center, spacing: 12) {
            ProgressView(value: progress) {
                Text("Downloading \(displayName)…")
            } currentValueLabel: {
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            Button("Cancel Download", action: controller.cancel)
        }
    }

    private var microphoneCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label("Microphone", systemImage: "mic")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if canContinue {
                    setupStatus("Microphone ready", active: true, colorScheme: colorScheme)
                }
                if canContinue || (canPreview && previewMessage != nil) {
                    Button(canContinue ? "Test again" : "Retry", action: startPreview)
                        .buttonStyle(.link)
                        .font(.system(size: 12.5))
                }
            }
            .frame(minHeight: 26)

            if micStatus == .authorized {
                VStack(alignment: .leading, spacing: 0) {
                    transcriptBox
                    ZStack {
                        if listening || transcribing {
                            DictationWaveformPill(
                                isHandsFree: false,
                                isTranscribing: transcribing,
                                samples: bars,
                                reduceMotion: reduceMotion
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .padding(.top, 10)

                    Text(microphoneStatus)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 20, alignment: .topLeading)
                        .padding(.top, 8)
                }
            } else {
                VStack(spacing: 12) {
                    setupBadge("mic", size: 52, iconSize: 24, colorScheme: colorScheme)
                    Text(micStatus == .notDetermined
                         ? "Grant access so Rage Dictation can hear you and run a quick live test."
                         : "Allow Rage Dictation to use your microphone in Privacy & Security.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    if micStatus == .notDetermined {
                        Button("Allow Microphone Access", action: requestMicrophone)
                            .buttonStyle(OnboardingButtonStyle(.primary, large: true))
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Open Microphone Settings") { openSetupPrivacy("Microphone") }
                            .buttonStyle(OnboardingButtonStyle(.primary, large: true))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 162)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(minHeight: 244, alignment: .topLeading)
        .setupCard(radius: 16)
    }

    private var microphoneStatus: String {
        if let previewMessage { return previewMessage }
        if canContinue { return "Transcription verified. Your result stays saved as you move between steps." }
        if listening { return "Listening live — keep speaking or pause to finish." }
        return "Speak a short sentence to verify transcription."
    }

    private var transcriptBox: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ScrollView {
            transcriptContent
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        }
        .frame(height: 84, alignment: .topLeading)
        .background(setupInset(colorScheme), in: shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1))
        .accessibilityLabel("Microphone transcript")
    }

    @ViewBuilder
    private var transcriptContent: some View {
        let text = canContinue ? controller.passedAudioPreviewTranscript : committed
        if !text.isEmpty || !volatile.isEmpty {
            let tail = volatile.isEmpty ? "" : (text.isEmpty ? volatile : " \(volatile)")
            (Text(text).foregroundColor(.primary)
                + Text(tail).foregroundColor(.secondary))
                .font(.system(size: 14.5))
        } else {
            Text(placeholderText)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        }
    }

    private var placeholderText: String {
        if !engineReady { return "Waiting for the speech engine to be ready…" }
        if transcribing { return "Transcribing…" }
        if listening { return "Listening… Say a few words." }
        if previewMessage != nil { return "Say a few words to test your microphone." }
        return "Starting microphone preview…"
    }

    private func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            Task { @MainActor in refreshMicrophone() }
        }
    }

    private func refreshMicrophone() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard micStatus != status else { return }
        micStatus = status
        controller.onPermissionsUpdated()
        if status != .authorized { invalidatePreview() }
    }

    private func changeEngine(_ engine: SpeechEngine) {
        guard controller.speechEngine != engine else { return }
        invalidatePreview()
        controller.selectEngine(engine)
    }

    private func changeModel(_ name: String) {
        guard modelName != name else { return }
        invalidatePreview()
        requestedModelName = name
        previousDownloadError = controller.downloadError
        if hasSelectedModel {
            controller.select(name)
            if controller.activeModelName == name { requestedModelName = nil }
        }
        startPreviewIfReady()
    }

    private func invalidatePreview() {
        lastProcessedSeq = previewEnvelope?.seq
        didAttemptPreview = false
        resetPreview()
        onCancelPreview()
    }

    private func resetPreview() {
        bars = Array(repeating: 0, count: 24)
        listening = false
        transcribing = false
        committed = ""
        volatile = ""
        previewMessage = nil
    }

    private func startPreviewIfReady() {
        guard !didAttemptPreview, canPreview, !isPassedForCurrentEngine else { return }
        startPreview()
    }

    private func startPreview() {
        guard canPreview else { return }
        lastProcessedSeq = previewEnvelope?.seq
        didAttemptPreview = true
        resetPreview()
        listening = true
        onRetry()
    }

    private func appendCommitted(_ raw: String) {
        let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !piece.isEmpty else { return }
        if committed.isEmpty {
            committed = piece
        } else if piece.hasPrefix(committed) {
            committed = piece
        } else if !committed.hasSuffix(piece) {
            committed += " " + piece
        }
    }

    private func persistPassedPreview(_ transcript: String) {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        controller.passedAudioPreviewEngine = controller.speechEngine
        controller.passedAudioPreviewTranscript = trimmed
    }

    private func processPreviewEvent() {
        guard let envelope = previewEnvelope, envelope.seq != lastProcessedSeq else { return }
        lastProcessedSeq = envelope.seq
        didAttemptPreview = true
        switch envelope.event {
        case .listening:
            listening = true
            transcribing = false
            previewMessage = nil
        case .waveform(let values):
            let normalized = (0..<24).map { index -> Double in
                guard values.indices.contains(index), values[index].isFinite else { return 0 }
                return min(max(values[index], 0), 1)
            }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.09)) { bars = normalized }
        case .volatile(let text):
            volatile = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .committed(let text):
            appendCommitted(text)
            volatile = ""
            persistPassedPreview(committed)
        case .transcribing:
            listening = false
            transcribing = true
        case .finished(let text):
            let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let previousCommitted = committed
            resetPreview()
            if !result.isEmpty {
                committed = result.hasPrefix(previousCommitted) || result.count >= previousCommitted.count
                    ? result : previousCommitted
            } else {
                committed = previousCommitted
            }
            if !committed.isEmpty {
                persistPassedPreview(committed)
            } else {
                previewMessage = "No speech was detected. Choose Retry and say a few words."
            }
        case .cancelled:
            let kept = isPassedForCurrentEngine ? controller.passedAudioPreviewTranscript : ""
            resetPreview()
            if !kept.isEmpty {
                committed = kept
            } else {
                previewMessage = "Microphone preview was cancelled. Choose Retry to try again."
            }
        case .failed(let message):
            resetPreview()
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            previewMessage = detail.isEmpty ? "Microphone preview failed. Choose Retry to try again." : detail
        }
    }
}

@MainActor
struct OnboardingKeyboardView: View {
    @ObservedObject private var controller: SettingsWindowController
    private let onBack: () -> Void
    private let onContinue: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var keyboard = KeyboardSetupState()

    init(controller: SettingsWindowController, onBack: @escaping () -> Void, onContinue: @escaping () -> Void) {
        self.controller = controller
        self.onBack = onBack
        self.onContinue = onContinue
    }

    private var accessibilityModeActive: Bool {
        OnboardingAccessibilityGuide.isAccessibilityModeActive(
            savedMode: controller.textInsertionMode, choseAccessibility: keyboard.choseAccessibility
        )
    }

    private var canContinue: Bool {
        if accessibilityModeActive {
            return accessibilityTrusted && controller.textInsertionMode == .accessibility
        }
        return keyboard.isActivated && controller.textInsertionMode == .inputMethod
    }

    var body: some View {
        setupScreen(
            onBack: onBack, onContinue: onContinue, stepSatisfied: canContinue,
            hasCompletedOnboarding: controller.defaults.bool(forKey: "hasCompletedOnboarding")
        ) { size in
            VStack(spacing: 14) {
                VStack(spacing: 5) {
                    HStack(spacing: 11) {
                        setupBadge("keyboard", size: 38, iconSize: 21, colorScheme: colorScheme, active: canContinue)
                        Text("Add Rage Dictation Keyboard")
                            .font(.system(size: 25, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    Text("Types into any app natively—no Accessibility permission needed.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .top, spacing: SetupLayout.cardSpacing) {
                    keyboardStep(1, action: "Click **Edit…**", image: "step1-edit",
                                 aspect: 472 / 126, ring: CGRect(x: 0.841, y: 0.305, width: 0.140, height: 0.262))
                    keyboardStep(2, action: "Click **+**", image: "step2-plus",
                                 aspect: 640 / 469, ring: CGRect(x: 0.006, y: 0.906, width: 0.066, height: 0.090),
                                 circularHighlight: true)
                    keyboardStep(3, action: "Select **Rage Dictation** → **Add**", image: "step3-add",
                                 aspect: SetupLayout.addImageAspect, ring: CGRect(x: 0.830, y: 0.872, width: 0.144, height: 0.092))
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("How to add Rage Dictation in System Settings")

                keyboardDetails
            }
            .multilineTextAlignment(.center)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: size.height)
        }
        .onAppear {
            refreshAccessibility()
            refreshKeyboard(allowModeSwitch: !accessibilityModeActive)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccessibility()
            refreshKeyboard()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(rawValue: kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        )) { _ in refreshKeyboard() }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(rawValue: kTISNotifySelectedKeyboardInputSourceChanged as String)
        )) { _ in refreshKeyboard() }
        .task {
            while !Task.isCancelled && (keyboard.shouldPoll || accessibilityModeActive) {
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                refreshAccessibility()
                refreshKeyboard()
            }
        }
        .sheet(isPresented: $controller.showAccessibilityBackup) { accessibilitySheet }
    }

    private var keyboardDetails: some View {
        let status = controller.inputMethodStatus
        return VStack(spacing: 8) {
            Button("Add Keyboard in System Settings", action: openKeyboardSettings)
                .buttonStyle(OnboardingButtonStyle(canContinue ? .native : .primary, large: true))

            if accessibilityModeActive {
                Text("Accessibility mode is currently active")
                    .font(.system(size: 13, weight: .semibold))
                setupStatus(accessibilityTrusted ? "Accessibility Granted" : "Accessibility Access Needed",
                            active: accessibilityTrusted, colorScheme: colorScheme)
            } else {
                setupStatus(keyboard.isActivated ? "Keyboard Activated" : "Waiting for Keyboard…",
                            active: keyboard.isActivated, colorScheme: colorScheme)
            }

            HStack(spacing: 8) {
                Button(accessibilityModeActive ? "Accessibility Instructions…" : "Need Accessibility instead?") {
                    controller.showAccessibilityBackup = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointingHandCursor()

                if accessibilityModeActive, !accessibilityTrusted {
                    Button("Request Accessibility Access", action: requestAccessibility)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .pointingHandCursor()
                }
            }

            if !accessibilityModeActive, status.isInstalled, !status.isRegistered {
                Text(status.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if !accessibilityModeActive, keyboard.isActivated, !status.isSelected,
                      !(status.isConnected && status.hasActiveClient) {
                Text("Select Rage Dictation from the Input menu to switch to it.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if let error = controller.inputMethodError, !accessibilityModeActive {
                setupError(error)
            }
        }
    }

    private func keyboardStep(
        _ number: Int, action: LocalizedStringKey, image name: String, aspect: CGFloat, ring: CGRect,
        circularHighlight: Bool = false, imageHeight: CGFloat = SetupLayout.imageHeight
    ) -> some View {
        let matte = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let matteColor = colorScheme == .dark
            ? Color(red: 24 / 255, green: 26 / 255, blue: 30 / 255)
            : Color(red: 30 / 255, green: 32 / 255, blue: 36 / 255)
        let ringColor = Color(red: 90 / 255, green: 200 / 255, blue: 250 / 255)

        return VStack(alignment: .leading, spacing: 8) {
            GeometryReader { matteGeometry in
                if let image = OnboardingResources.keyboardStepImage(named: name) {
                    let width = min(max(0, matteGeometry.size.width - 2 * SetupLayout.imageInset), imageHeight * aspect)
                    let height = width / aspect
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay {
                            GeometryReader { imageGeometry in
                                // The HTML positions the ring relative to the fitted image, excluding the matte.
                                let size = imageGeometry.size
                                let width = size.width * ring.width
                                let height = size.height * ring.height
                                let outline = RoundedRectangle(cornerRadius: circularHighlight ? min(width, height) / 2 : 6)
                                outline
                                    .inset(by: -2)
                                    .strokeBorder(Color(red: 10 / 255, green: 132 / 255, blue: 1).opacity(0.35), lineWidth: 2)
                                    .overlay {
                                        outline.strokeBorder(ringColor, lineWidth: 2)
                                            .shadow(color: ringColor.opacity(0.45), radius: 5)
                                    }
                                    .frame(width: width, height: height)
                                    .position(x: size.width * ring.midX, y: size.height * ring.midY)
                            }
                        }
                        .position(x: matteGeometry.size.width / 2, y: matteGeometry.size.height / 2)
                }
            }
            .frame(height: imageHeight + 2 * SetupLayout.imageInset)
            .background(matteColor, in: matte)
            .clipShape(matte)
            .overlay(matte.strokeBorder(colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.16), lineWidth: 1))
            .accessibilityHidden(true)

            HStack(spacing: 7) {
                Text("\(number)")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(setupBlueInk(colorScheme))
                    .frame(width: 19, height: 19)
                    .background(setupBlueFill(colorScheme), in: Circle())
                Text(action)
                    .font(.system(size: 12, weight: .semibold))
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 2)
            .accessibilityElement(children: .combine)
        }
        .padding(SetupLayout.cardPadding)
        .padding(.bottom, 1)
        .frame(minWidth: SetupLayout.cardWidth, maxWidth: .infinity, alignment: .leading)
        .setupCard(radius: 14)
    }

    private var accessibilitySheet: some View {
        VStack(spacing: 14) {
            setupBadge("shield", size: 52, iconSize: 26, colorScheme: colorScheme, active: accessibilityTrusted)
            Text(OnboardingAccessibilityGuide.title())
                .font(.system(size: 20, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(OnboardingAccessibilityGuide.summary())
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: 620)

            HStack(alignment: .top, spacing: SetupLayout.cardSpacing) {
                ForEach(OnboardingAccessibilityGuide.cards(), id: \.number) { card in
                    keyboardStep(card.number, action: LocalizedStringKey(card.action), image: card.imageName,
                                 aspect: card.aspectRatio, ring: card.highlightRect,
                                 circularHighlight: card.circularHighlight, imageHeight: 220)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("How to grant Accessibility access in System Settings")

            if accessibilityTrusted {
                setupStatus("Accessibility Granted", active: true, colorScheme: colorScheme)
            } else {
                Button("Request Accessibility Access", action: requestAccessibility)
                    .buttonStyle(OnboardingButtonStyle(.primary, large: true))
                    .pointingHandCursor()
            }

            Button(accessibilityTrusted ? "Done" : "Cancel") { controller.showAccessibilityBackup = false }
                .buttonStyle(OnboardingButtonStyle(.native))
                .keyboardShortcut(.cancelAction)
                .pointingHandCursor()
        }
        .multilineTextAlignment(.center)
        .padding(26)
        .frame(width: 700)
        .onAppear { refreshAccessibility(choosingAccessibility: true) }
        .task(id: accessibilityTrusted) {
            while !accessibilityTrusted {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                refreshAccessibility()
            }
        }
    }

    private func openKeyboardSettings() {
        keyboard = KeyboardSetupState()
        controller.refreshInputMethodStatus()
        if InputMethodInstaller.needsInstallOrUpgrade() {
            controller.installInputMethod(selectAfterInstall: false)
        } else if !controller.inputMethodStatus.isRegistered {
            controller.registerInputMethod()
        }
        controller.openKeyboardInputSourcesSettings()
        refreshKeyboard()
    }

    private func refreshKeyboard(allowModeSwitch: Bool = true) {
        controller.refreshInputMethodStatus()
        let status = controller.inputMethodStatus
        // Preserve saved Accessibility mode until the keyboard is newly activated.
        let canSwitch = allowModeSwitch && (!accessibilityModeActive || !keyboard.isActivated)
        if canSwitch, status.isEnabled && !status.isSelected && !keyboard.didAutoSelect {
            keyboard.didAutoSelect = controller.selectInputMethodSource(openSettingsOnFailure: false)
        }
        keyboard.isActivated = controller.inputMethodStatus.isActivated
        if canSwitch, keyboard.isActivated {
            keyboard.choseAccessibility = false
            if controller.textInsertionMode != .inputMethod {
                controller.selectTextInsertionMode(.inputMethod)
            }
        }
    }

    private func requestAccessibility() {
        AccessibilityPermission.request()
        refreshAccessibility(choosingAccessibility: true)
    }

    private func refreshAccessibility(choosingAccessibility: Bool = false) {
        let trusted = AXIsProcessTrusted()
        let trustChanged = trusted != accessibilityTrusted
        accessibilityTrusted = trusted
        if trusted, choosingAccessibility || (trustChanged && controller.showAccessibilityBackup) {
            keyboard.choseAccessibility = true
            if controller.textInsertionMode != .accessibility {
                controller.selectTextInsertionMode(.accessibility)
            }
        }
        if trustChanged { controller.onPermissionsUpdated() }
    }
}

private func setupScreen<Content: View>(
    onBack: @escaping () -> Void,
    onContinue: @escaping () -> Void,
    stepSatisfied: Bool,
    hasCompletedOnboarding: Bool,
    @ViewBuilder content: @escaping (CGSize) -> Content
) -> some View {
    let canContinue = OnboardingStepProgressPolicy.canContinue(
        stepSatisfied: stepSatisfied, hasCompletedOnboarding: hasCompletedOnboarding
    )
    return VStack(spacing: 0) {
        GeometryReader { viewport in
            ScrollView {
                content(viewport.size)
                    .padding(.horizontal, SetupLayout.screenPadding)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }

        HStack(spacing: 8) {
            Button("Back", action: onBack)
                .buttonStyle(OnboardingButtonStyle(.native))
            Spacer()
            Button("Continue", action: onContinue)
                .buttonStyle(OnboardingButtonStyle(canContinue ? .primary : .native))
                .disabled(!canContinue)
        }
        .padding(.horizontal, SetupLayout.screenPadding)
        .padding(.top, 20)
        .padding(.bottom, 26)
    }
}

private func setupBadge(
    _ icon: String, size: CGFloat, iconSize: CGFloat, colorScheme: ColorScheme, active: Bool = false
) -> some View {
    Image(systemName: icon)
        .font(.system(size: iconSize, weight: .medium))
        .foregroundStyle(active ? setupGreenInk(colorScheme) : setupBlueInk(colorScheme))
        .frame(width: size, height: size)
        .background(
            active ? setupGreenFill(colorScheme) : setupBlueFill(colorScheme),
            in: RoundedRectangle(cornerRadius: size == 38 ? 11 : 15)
        )
        .accessibilityHidden(true)
}

private func setupBlueInk(_ colorScheme: ColorScheme) -> Color {
    colorScheme == .dark
        ? Color(red: 140 / 255, green: 200 / 255, blue: 1)
        : Color(red: 0, green: 95 / 255, blue: 196 / 255)
}

private func setupBlueFill(_ colorScheme: ColorScheme) -> Color {
    colorScheme == .dark
        ? Color(red: 10 / 255, green: 132 / 255, blue: 1).opacity(0.18)
        : Color(red: 0, green: 122 / 255, blue: 1).opacity(0.11)
}

private func setupGreenInk(_ colorScheme: ColorScheme) -> Color {
    colorScheme == .dark
        ? Color(red: 106 / 255, green: 229 / 255, blue: 134 / 255)
        : Color(red: 22 / 255, green: 118 / 255, blue: 53 / 255)
}

private func setupGreenFill(_ colorScheme: ColorScheme) -> Color {
    colorScheme == .dark
        ? Color(red: 48 / 255, green: 209 / 255, blue: 88 / 255).opacity(0.15)
        : Color(red: 52 / 255, green: 199 / 255, blue: 89 / 255).opacity(0.13)
}

private func setupInset(_ colorScheme: ColorScheme) -> Color {
    colorScheme == .dark ? .white.opacity(0.06) : Color(red: 32 / 255, green: 40 / 255, blue: 62 / 255).opacity(0.048)
}

private func setupStatus(_ title: String, active: Bool, colorScheme: ColorScheme) -> some View {
    HStack(spacing: 6) {
        Image(systemName: active ? "checkmark" : "circle.fill")
            .font(.system(size: active ? 11 : 7, weight: .semibold))
            .foregroundStyle(active ? setupGreenInk(colorScheme) : Color(nsColor: .systemOrange))
            .accessibilityHidden(true)
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(active ? setupGreenInk(colorScheme) : .secondary)
    }
    .padding(.horizontal, active ? 10 : 12)
    .padding(.vertical, 5)
    .background(active ? setupGreenFill(colorScheme) : setupInset(colorScheme), in: Capsule())
}

private func setupError(_ message: String) -> some View {
    Label(message, systemImage: "exclamationmark.circle")
        .font(.caption)
        .foregroundStyle(.red)
        .fixedSize(horizontal: false, vertical: true)
}

@MainActor
private func openSetupPrivacy(_ pane: String) {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") else { return }
    NSWorkspace.shared.open(url)
}

private extension View {
    func setupCard(radius: CGFloat = 16) -> some View {
        modifier(SetupCardModifier(radius: radius))
    }
}

private struct SetupCardModifier: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = colorScheme == .dark
            ? Color(red: 52 / 255, green: 54 / 255, blue: 62 / 255).opacity(0.76)
            : Color.white.opacity(0.84)
        let border = colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color(red: 28 / 255, green: 36 / 255, blue: 54 / 255).opacity(0.10)
        content
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
    }
}
