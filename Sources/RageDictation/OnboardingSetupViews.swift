import AppKit
import ApplicationServices
import AVFoundation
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

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    setupHeading("Audio", icon: "waveform")
                    engineCard
                    microphoneCard
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            setupFooter(onBack: onBack, onContinue: onContinue, canContinue: canPreview && !committed.isEmpty, backLeading: true) {
                EmptyView()
            }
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
            startPreviewIfReady()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMicrophone()
        }
        .onChange(of: canPreview) { _, ready in
            if ready { startPreviewIfReady() }
        }
        .onChange(of: previewEnvelope?.seq) { _, _ in processPreviewEvent() }
        .onChange(of: controller.speechEngine) { _, _ in
            if !engineReady { enginesExpanded = true }
            startPreviewIfReady()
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
            HStack(spacing: 12) {
                Image(systemName: engineIcon)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 35, height: 35)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(controller.speechEngine.displayName).font(.headline)
                    Text(controller.speechEngine == .speechAnalyzer && appleAvailable
                         ? "The fastest on-device engine on Mac. No reason to change it."
                         : controller.engineStatus.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(enginesExpanded ? "Hide engines" : "Change engine…") {
                    enginesExpanded.toggle()
                }
                .buttonStyle(.link)
            }
            if enginesExpanded {
                engineChoice(.speechAnalyzer, detail: appleAvailable
                             ? "Native streaming · Apple speech assets only" : SpeechAnalyzerEngine.status().summary,
                             available: appleAvailable)
                engineChoice(.whisperCpp, detail: "Local .bin model · VAD streaming with whisper-server or whisper-cli")
                if controller.speechEngine == .whisperCpp {
                    whisperModels.padding(.leading, 24)
                }
                engineChoice(.parakeet, detail: ParakeetEngine.status().isAvailable
                             ? "Parakeet TDT v3 · ~480 MB · Apple Silicon (arm64) · FluidAudio · Batch only"
                             : ParakeetEngine.status().summary,
                             available: ParakeetEngine.status().isAvailable)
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
                Text("Microphone").font(.headline)
                if micStatus == .authorized {
                    setupStatus("Granted", active: true)
                }
                Spacer()
                if micStatus == .notDetermined {
                    Button("Grant Microphone", action: requestMicrophone)
                        .buttonStyle(.borderedProminent)
                } else if micStatus != .authorized {
                    Button("Open Privacy & Settings") { openSetupPrivacy("Microphone") }
                } else if previewMessage != nil || !committed.isEmpty && !listening && !transcribing {
                    Button("Retry") { startPreview() }.disabled(!canPreview)
                }
            }
            VStack(spacing: 8) {
                Text(previewText)
                    .foregroundStyle(committed.isEmpty && volatile.isEmpty ? Color.secondary : Color.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if listening || transcribing {
                    HStack(spacing: 3) {
                        ForEach(bars.indices, id: \.self) { index in
                            Capsule()
                                .fill(Color.accentColor.opacity(0.65))
                                .frame(width: 3, height: 3 + 31 * bars[index])
                        }
                    }
                    .frame(height: 34)
                    .accessibilityHidden(true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 120)
            .setupCard(radius: 10, background: Color(nsColor: .controlBackgroundColor))
        }
        .padding(16)
        .setupCard()
    }

    private var previewText: String {
        if let previewMessage { return previewMessage }
        switch micStatus {
        case .notDetermined: return "Waiting for microphone access…"
        case .authorized: break
        default: return "Microphone access is off. Allow Rage Dictation in Privacy & Security."
        }
        if !engineReady { return "Waiting for the speech engine to be ready…" }
        let transcript = [committed, volatile].filter { !$0.isEmpty }.joined(separator: " ")
        if !transcript.isEmpty { return transcript }
        if transcribing { return "Transcribing…" }
        if listening { return "Listening… Say a few words." }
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
        guard !didAttemptPreview, canPreview else { return }
        startPreview()
    }

    private func startPreview() {
        guard canPreview else { return }
        lastProcessedSeq = previewEnvelope?.seq
        didAttemptPreview = true
        resetPreview()
        onRetry()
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
            committed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            volatile = ""
        case .transcribing:
            listening = false
            transcribing = true
        case .finished(let text):
            let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
            resetPreview()
            committed = result
            if result.isEmpty {
                previewMessage = "No speech was detected. Choose Retry and say a few words."
            }
        case .cancelled:
            resetPreview()
            previewMessage = "Microphone preview was cancelled. Choose Retry to try again."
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
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        setupHeading("Keyboard", icon: "keyboard")
                        if geometry.size.width >= 680 {
                            HStack(spacing: 23) {
                                settingsInstructions.frame(width: (geometry.size.width - 71) * 0.63)
                                keyboardDetails.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 16) {
                                settingsInstructions
                                keyboardDetails
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }
            }
            setupFooter(onBack: onBack, onContinue: onContinue, canContinue: canContinue) {
                Button("Need Accessibility instead?") { controller.showAccessibilityBackup = true }
                    .buttonStyle(.link)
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Why Keyboard instead of Accessibility?")
                .font(.system(size: 17, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Apple’s native Input Method types at your cursor. You never need to grant system-wide Accessibility access.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if keyboardActivated && !choseAccessibility {
                Button("Open Keyboard Settings", action: openKeyboardSettings)
                    .buttonStyle(.bordered)
            } else {
                Button("Open Keyboard Settings", action: openKeyboardSettings)
                    .buttonStyle(.borderedProminent)
            }
            setupStatus(keyboardActivated ? "Activated" : "Waiting for Keyboard…", active: keyboardActivated)
            if choseAccessibility {
                Text(accessibilityTrusted ? "Using Accessibility." : "Restore Accessibility access to continue.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if keyboardActivated {
                Text("Rage Dictation added under English.")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            } else if controller.inputMethodStatus.isEnabled {
                Text("Rage Dictation added under English. Select it from the Input menu to activate it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if controller.inputMethodStatus.isInstalled {
                Text(controller.inputMethodStatus.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = controller.inputMethodError {
                setupError(error)
            }
        }
    }

    private var settingsInstructions: some View {
        VStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                    Text("System Settings").fontWeight(.semibold)
                    Spacer()
                }
                .padding(9)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 4) {
                            instructionNumber(1)
                            Text("Keyboard").fontWeight(.semibold)
                        }
                        .padding(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        Text("General")
                        Text("Accessibility")
                        Text("Privacy & Security")
                    }
                    .foregroundStyle(.secondary)
                    .frame(width: 105, alignment: .leading)
                    .padding(6)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(nsColor: .controlBackgroundColor))
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Keyboard").font(.headline)
                        HStack {
                            Text("Key repeat rate")
                            Spacer()
                            Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .setupCard(radius: 5)
                        HStack(spacing: 4) {
                            instructionNumber(2)
                            Text("Input Sources")
                            Spacer()
                            Text("Edit…").padding(.horizontal, 6).padding(.vertical, 3).setupCard(radius: 4)
                        }
                        .padding(6)
                        .setupCard(radius: 5)
                    }
                    .padding(9)
                }
                .fixedSize(horizontal: false, vertical: true)
                settingsPicker
                    .padding(.leading, 54)
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
            }
            .font(.system(size: 11))
            .setupCard(radius: 13)
            .accessibilityHidden(true)

            Text("Keyboard → Input Sources → Edit… → + → English → Rage Dictation")
                .multilineTextAlignment(.center)
                .font(.caption)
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
        Image(systemName: "\(number).circle.fill")
            .font(.system(size: 14))
            .foregroundStyle(Color.accentColor)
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
        controller.refreshInputMethodStatus()
        if !controller.inputMethodStatus.isInstalled {
            controller.installInputMethod()
        }
        controller.openKeyboardInputSourcesSettings()
        refreshKeyboard()
    }

    private func refreshKeyboard() {
        controller.refreshInputMethodStatus()
        let status = controller.inputMethodStatus
        guard status.isSelected || (status.isConnected && status.hasActiveClient) else { return }
        keyboardActivated = true
        if !choseAccessibility, controller.textInsertionMode != .inputMethod {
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
    Label {
        Text(title).font(.title2.weight(.semibold))
    } icon: {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 36, height: 36)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
    .accessibilityAddTraits(.isHeader)
}

private func setupFooter<Leading: View>(
    onBack: @escaping () -> Void,
    onContinue: @escaping () -> Void,
    canContinue: Bool,
    backLeading: Bool = false,
    @ViewBuilder leading: () -> Leading
) -> some View {
    VStack(spacing: 0) {
        Divider()
        HStack(spacing: 8) {
            if backLeading { Button("Back", action: onBack) }
            else { leading() }
            Spacer()
            if !backLeading { Button("Back", action: onBack) }
            Button("Continue", action: onContinue)
                .buttonStyle(.borderedProminent)
                .disabled(!canContinue)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }
    .background(Color(nsColor: .windowBackgroundColor))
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
    func setupCard(radius: CGFloat = 14, background: Color = Color(nsColor: .underPageBackgroundColor)) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return self.background(background, in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1))
    }
}
