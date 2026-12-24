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

    private var appleAvailable: Bool {
        if #available(macOS 26.0, *) {
            return SpeechAnalyzerEngine.status().isAvailable
        }
        return false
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
        canPreview && (isPassedForCurrentEngine || !committed.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                setupHeading("Audio", icon: "waveform")
                    .padding(.bottom, 20)
                engineCard
                microphoneCard
                    .padding(.top, 15)
                setupFooter(onBack: onBack, onContinue: onContinue, canContinue: canContinue, backLeading: true) {
                    EmptyView()
                }
            }
            .padding(.top, 28)
            .padding(.horizontal, 34)
            .padding(.bottom, 30)
        }
        .onAppear {
            if !initialized {
                initialized = true
                if appleAvailable, controller.isEnginePreferencePristine, controller.speechEngine != .speechAnalyzer {
                    changeEngine(.speechAnalyzer)
                }
                enginesExpanded = !appleAvailable || !engineReady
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
            if !engineReady { enginesExpanded = true }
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
        VStack(alignment: .leading, spacing: 12) {
            if !appleAvailable {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "apple.logo").font(.title2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Upgrade to macOS 26 Tahoe.").font(.callout.weight(.semibold))
                        Text("Unlock SpeechAnalyzer, the fastest on-device engine on Mac.")
                            .font(.callout)
                    }
                }
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            }
            if appleAvailable {
                HStack(spacing: 12) {
                    Image(systemName: engineIcon)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 35, height: 35)
                        .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(controller.speechEngine.displayName).font(.system(size: 14, weight: .semibold))
                        Text(controller.speechEngine == .speechAnalyzer
                             ? "The fastest on-device engine on Mac. No reason to change it."
                             : "SpeechAnalyzer delivers the fastest native experience on Tahoe.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button(enginesExpanded ? "Hide engines" : "Change engine…") {
                        enginesExpanded.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
                }
            }
            if enginesExpanded || !appleAvailable {
                if appleAvailable {
                    engineChoice(.speechAnalyzer, detail: "Native streaming · Apple speech assets only", available: true)
                }
                engineChoice(.whisperCpp, detail: "Local .bin model · VAD streaming with whisper-server or whisper-cli")
                if controller.speechEngine == .whisperCpp {
                    whisperModels.padding(.leading, 24)
                }
                engineChoice(.parakeet, detail: ParakeetEngine.status().isAvailable
                             ? "Parakeet TDT v3 · ~480 MB · Apple Silicon (arm64) · FluidAudio · Batch only"
                             : ParakeetEngine.status().summary,
                             available: ParakeetEngine.status().isAvailable)
                if appleAvailable {
                    Text("Other engines miss Tahoe’s fastest native experience.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                }
            }
            if controller.speechEngine == .whisperCpp {
                let hasBinary = controller.hasReadyLocalSetup().hasExecutable
                Label(hasBinary ? "whisper.cpp executable ready" : "Install whisper-cli or whisper-server.",
                      systemImage: hasBinary ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(hasBinary ? Color.secondary : Color.orange)
                Label(hasSelectedModel ? "Selected model ready" : "Download the selected Whisper model.",
                      systemImage: hasSelectedModel ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(hasSelectedModel ? Color.secondary : Color.orange)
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
        .padding(16)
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
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            Button {
                changeEngine(engine)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(engine.displayName).font(.callout.weight(.semibold))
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
        let progress = controller.downloadProgress.isFinite ? min(max(controller.downloadProgress, 0), 1) : 0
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
            if let downloading = controller.downloadingModelName {
                ProgressView(value: progress) {
                    Text("Downloading \(ModelCatalog.builtIn.first { $0.name == downloading }?.displayName ?? downloading)…")
                } currentValueLabel: {
                    Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Button("Cancel Download", action: controller.cancel)
            } else if let model, !hasSelectedModel {
                Button("Download Model") {
                    previousDownloadError = nil
                    controller.download(model)
                }
            }
        }
    }

    private var microphoneCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 5) {
                    Text("Microphone").font(.system(size: 14, weight: .semibold))
                    if micStatus == .authorized {
                        Text("✓")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                            .accessibilityLabel("Granted")
                    }
                }
                Spacer()
                if micStatus == .notDetermined {
                    Button("Grant Microphone", action: requestMicrophone)
                        .buttonStyle(OnboardingButtonStyle(.primary))
                } else if micStatus != .authorized {
                    Button("Open Privacy & Settings") { openSetupPrivacy("Microphone") }
                        .buttonStyle(OnboardingButtonStyle(.native))
                } else if !listening && !transcribing && (isPassedForCurrentEngine || !committed.isEmpty) {
                    Button("Test again") { startPreview() }
                        .buttonStyle(.link)
                        .font(.system(size: 12, weight: .medium))
                        .disabled(!canPreview)
                } else if !listening && !transcribing && previewMessage != nil {
                    Button("Retry") { startPreview() }
                        .buttonStyle(OnboardingButtonStyle(.native))
                        .disabled(!canPreview)
                }
            }
            .frame(minHeight: 34)

            transcriptBox

            ZStack {
                Color.clear
                if listening || transcribing {
                    DictationWaveformPill(
                        isHandsFree: false,
                        isTranscribing: transcribing,
                        samples: bars,
                        reduceMotion: reduceMotion
                    )
                } else if let previewMessage, !previewMessage.isEmpty {
                    Text(previewMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .multilineTextAlignment(.center)
                } else if micStatus == .authorized && engineReady && !committed.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        Text("Microphone working.")
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    }
                    .font(.system(size: 12, weight: .medium))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 52)
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 16)
        .setupCard(radius: 15)
    }

    private var transcriptBox: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return ScrollView {
            transcriptContent
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84, alignment: .topLeading)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.22), in: shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1))
    }

    @ViewBuilder
    private var transcriptContent: some View {
        if !committed.isEmpty || !volatile.isEmpty {
            let tail = volatile.isEmpty ? "" : (committed.isEmpty ? volatile : " \(volatile)")
            (Text(committed).foregroundColor(.primary)
                + Text(tail).foregroundColor(.secondary))
                .font(.system(size: 14))
        } else {
            Text(placeholderText)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        }
    }

    private var placeholderText: String {
        switch micStatus {
        case .notDetermined: return "Waiting for microphone access…"
        case .authorized: break
        default: return "Microphone access is off. Allow Rage Dictation in Privacy & Security."
        }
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

    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var keyboardActivated = false
    @State private var attemptedAutoSelect = false
    @State private var choseAccessibility: Bool

    init(controller: SettingsWindowController, onBack: @escaping () -> Void, onContinue: @escaping () -> Void) {
        self.controller = controller
        self.onBack = onBack
        self.onContinue = onContinue
        _choseAccessibility = State(initialValue:
            controller.defaults.string(forKey: TextInsertionMode.defaultsKey) == TextInsertionMode.accessibility.rawValue
        )
    }

    private var canContinue: Bool {
        if choseAccessibility {
            return accessibilityTrusted && controller.textInsertionMode == .accessibility
        }
        return keyboardActivated && controller.textInsertionMode == .inputMethod
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    setupHeading("Keyboard", icon: "keyboard")
                        .padding(.bottom, 20)
                    if geometry.size.width >= 680 {
                        HStack(alignment: .center, spacing: 23) {
                            settingsInstructions.frame(width: (geometry.size.width - 91) * 0.63)
                            keyboardDetails.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            settingsInstructions
                            keyboardDetails
                        }
                    }
                    setupFooter(onBack: onBack, onContinue: onContinue, canContinue: canContinue) {
                        Button("Need Accessibility instead?") { controller.showAccessibilityBackup = true }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 28)
                .padding(.horizontal, 34)
                .padding(.bottom, 30)
            }
        }
        .onAppear {
            refreshKeyboard()
            refreshAccessibility()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshKeyboard()
            refreshAccessibility()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(rawValue: kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        )) { _ in refreshKeyboard() }
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: Notification.Name(rawValue: kTISNotifySelectedKeyboardInputSourceChanged as String)
        )) { _ in refreshKeyboard() }
        .task(id: keyboardActivated || choseAccessibility) {
            while !keyboardActivated && !choseAccessibility {
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                refreshKeyboard()
            }
        }
        .sheet(isPresented: $controller.showAccessibilityBackup) { accessibilitySheet }
    }

    private var keyboardDetails: some View {
        let status = controller.inputMethodStatus
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Why Keyboard instead of Accessibility?")
                    .font(.system(size: 18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Apple’s native Input Method types at your cursor. You never need to grant system-wide Accessibility access.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Open Keyboard Settings", action: openKeyboardSettings)
                .buttonStyle(OnboardingButtonStyle(keyboardActivated && !choseAccessibility ? .native : .primary))
            keyboardStatusChip(keyboardActivated ? "Activated" : "Waiting for Keyboard…", active: keyboardActivated)
            if choseAccessibility {
                Text(accessibilityTrusted ? "Using Accessibility." : "Restore Accessibility access to continue.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if keyboardActivated && (status.isSelected || (status.isConnected && status.hasActiveClient)) {
                Text("Rage Dictation added under English.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.accentColor)
            } else if keyboardActivated {
                Text("Rage Dictation added under English. Select it from the Input menu to switch to it.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if status.isInstalled {
                Text(status.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if let error = controller.inputMethodError {
                setupError(error)
            }
        }
    }

    private func keyboardStatusChip(_ title: String, active: Bool) -> some View {
        let dotColor = active ? Color(nsColor: .systemGreen) : Color(nsColor: .secondaryLabelColor)
        let textColor = active ? Color(nsColor: .systemGreen) : Color(nsColor: .secondaryLabelColor)
        let fill = active
            ? Color(nsColor: .systemGreen).opacity(0.14)
            : Color(nsColor: .quaternaryLabelColor).opacity(0.28)
        return HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(textColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var settingsInstructions: some View {
        VStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(Color(red: 1.0, green: 0.376, blue: 0.349)).frame(width: 7, height: 7)
                        Circle().fill(Color(red: 1.0, green: 0.741, blue: 0.180)).frame(width: 7, height: 7)
                        Circle().fill(Color(red: 0.157, green: 0.784, blue: 0.251)).frame(width: 7, height: 7)
                    }
                    Text("System Settings")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                Divider()
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            instructionNumber(1)
                            Text("Keyboard").fontWeight(.bold)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Text("General").padding(.horizontal, 5).padding(.vertical, 4)
                        Text("Accessibility").padding(.horizontal, 5).padding(.vertical, 4)
                        Text("Privacy & Security").padding(.horizontal, 5).padding(.vertical, 4)
                    }
                    .foregroundStyle(.secondary)
                    .frame(width: 118, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 9)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(nsColor: .quaternaryLabelColor).opacity(0.18))
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Keyboard")
                            .font(.system(size: 14, weight: .bold))
                            .padding(.bottom, 1)
                        HStack {
                            Text("Key repeat rate")
                            Spacer()
                            Text("Slow ━━━●━ Fast")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.2), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1))
                        HStack(spacing: 4) {
                            instructionNumber(2)
                            Text("Input Sources")
                            Spacer()
                            Text("Edit…")
                                .font(.system(size: 10))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.2), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1))
                        Spacer()
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(minHeight: 244)
            }
            .overlay(alignment: .topTrailing) {
                settingsPicker
                    .padding(.leading, 58)
                    .padding(.top, 143)
                    .padding(.trailing, 9)
            }
            .font(.system(size: 10))
            .frame(minHeight: 277)
            .setupCard(radius: 13)
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            .accessibilityHidden(true)

            Text("Keyboard → Input Sources → Edit… → + → English → Rage Dictation")
                .multilineTextAlignment(.center)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var settingsPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Input Sources").fontWeight(.semibold)
                Spacer()
                HStack(spacing: 4) {
                    instructionNumber(3)
                    Image(systemName: "plus").font(.caption.weight(.semibold))
                }
            }
            HStack(alignment: .top, spacing: 9) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("English")
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    Text("French").foregroundStyle(.secondary).padding(.leading, 5)
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("ABC").foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        instructionNumber(4)
                        Image(systemName: "waveform")
                        Text("Rage Dictation").fontWeight(.semibold)
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(5)
            .fixedSize(horizontal: false, vertical: true)
            .setupCard(radius: 5)
            Text(keyboardActivated ? "Added" : "Add")
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 3)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(8)
        .setupCard(radius: 9, background: Color(nsColor: .windowBackgroundColor))
        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }

    private func instructionNumber(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 15, height: 15)
            .background(Color(red: 0.031, green: 0.471, blue: 0.922), in: Circle())
    }

    private var accessibilitySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Accessibility backup").font(.title3.weight(.semibold))
            Text("Grant broad system-wide access only if you need global hotkeys and typing outside text fields, or want to suppress the macOS Dictation popup when you double-tap Right ⌘.")
            Text("Rage Dictation checks permission with `AXIsProcessTrusted()` and uses a `CGEvent` tap.")
                .foregroundStyle(.secondary)
            setupStatus(accessibilityTrusted ? "Accessibility granted" : "Waiting for Accessibility…", active: accessibilityTrusted)
            if !accessibilityTrusted {
                Text("Allow Rage Dictation in Privacy & Security to use this backup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Open Accessibility Settings") { openSetupPrivacy("Accessibility") }
                    .buttonStyle(.link)
                Spacer()
                Button("Done") { controller.showAccessibilityBackup = false }
                    .keyboardShortcut(.cancelAction)
                Button("Use Accessibility") {
                    guard AXIsProcessTrusted() else {
                        refreshAccessibility()
                        return
                    }
                    choseAccessibility = true
                    controller.selectTextInsertionMode(.accessibility)
                    controller.onPermissionsUpdated()
                    controller.showAccessibilityBackup = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(!accessibilityTrusted)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { refreshAccessibility() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                refreshAccessibility()
            }
        }
    }

    private func openKeyboardSettings() {
        if choseAccessibility { keyboardActivated = false }
        choseAccessibility = false
        attemptedAutoSelect = false
        controller.refreshInputMethodStatus()
        if !controller.inputMethodStatus.isInstalled {
            controller.installInputMethod(selectAfterInstall: false)
        } else if !controller.inputMethodStatus.isRegistered {
            controller.registerInputMethod()
        }
        controller.openKeyboardInputSourcesSettings()
        refreshKeyboard()
    }

    private func refreshKeyboard() {
        controller.refreshInputMethodStatus()
        guard !choseAccessibility else { return }
        let status = controller.inputMethodStatus
        if status.isEnabled && !status.isSelected && !attemptedAutoSelect {
            attemptedAutoSelect = true
            controller.selectInputMethodSource(openSettingsOnFailure: false)
        }
        keyboardActivated = controller.inputMethodStatus.isActivated
        if keyboardActivated, controller.textInsertionMode != .inputMethod {
            controller.selectTextInsertionMode(.inputMethod)
        }
    }

    private func refreshAccessibility() {
        let trusted = AXIsProcessTrusted()
        if trusted != accessibilityTrusted {
            accessibilityTrusted = trusted
            controller.onPermissionsUpdated()
        }
    }
}

private func setupHeading(_ title: String, icon: String) -> some View {
    HStack(spacing: 11) {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 35, height: 35)
            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
        Text(title)
            .font(.system(size: 30, weight: .bold))
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
}

private func setupFooter<Leading: View>(
    onBack: @escaping () -> Void,
    onContinue: @escaping () -> Void,
    canContinue: Bool,
    backLeading: Bool = false,
    @ViewBuilder leading: () -> Leading
) -> some View {
    HStack(spacing: 8) {
        if backLeading {
            Button("Back", action: onBack)
                .buttonStyle(OnboardingButtonStyle(.native))
        } else {
            leading()
        }
        Spacer()
        if !backLeading {
            Button("Back", action: onBack)
                .buttonStyle(OnboardingButtonStyle(.native))
        }
        Button("Continue", action: onContinue)
            .buttonStyle(OnboardingButtonStyle(canContinue ? .primary : .native))
            .disabled(!canContinue)
    }
    .padding(.top, 23)
}

private func setupStatus(_ title: String, active: Bool) -> some View {
    let color = active ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)
    return Label {
        Text(title)
    } icon: {
        Image(systemName: active ? "checkmark.circle.fill" : "circle.fill")
            .font(.system(size: active ? 12 : 7))
            .foregroundStyle(color)
    }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(color.opacity(0.18), in: Capsule())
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
    func setupCard(radius: CGFloat = 15, background: Color? = nil) -> some View {
        modifier(SetupCardModifier(radius: radius, background: background))
    }
}

private struct SetupCardModifier: ViewModifier {
    let radius: CGFloat
    let background: Color?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = background ?? (colorScheme == .dark ? Color.white.opacity(0.055) : Color(nsColor: .controlBackgroundColor))
        content
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.55 : 0.6), lineWidth: 1))
    }
}
