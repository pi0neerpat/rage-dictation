import AppKit
import DictationCore
import SwiftUI

enum OnboardingPracticeLayout {
    static let instructionHeight: CGFloat = 44
    static let hotkeyDividerTopSpacing: CGFloat = 20
    static let hotkeyControlSpacing: CGFloat = 9
}

struct OnboardingPracticeControls<Instruction: View, Control: View>: View {
    let instruction: Instruction
    let control: Control

    var body: some View {
        VStack(spacing: 0) {
            instruction
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(height: OnboardingPracticeLayout.instructionHeight)

            VStack(spacing: OnboardingPracticeLayout.hotkeyControlSpacing) {
                Divider().padding(.top, OnboardingPracticeLayout.hotkeyDividerTopSpacing)
                control
            }
            .layoutPriority(1)
        }
    }
}

enum OnboardingStep: Int, CaseIterable, Equatable {
    case intro = 0
    case audio = 1
    case keyboard = 2
    case practice = 3
    case ready = 4

    init?(cliName: String) {
        switch cliName {
        case "intro": self = .intro
        case "audio": self = .audio
        case "keyboard": self = .keyboard
        case "practice": self = .practice
        case "ready": self = .ready
        default: return nil
        }
    }
}

enum OnboardingCaptureCommand: Equatable {
    case startPreview
    case armPractice
    case press
    case release
    case finish
    case cancel
}

enum OnboardingCaptureEvent: Equatable {
    case listening(handsFree: Bool)
    case waveform([Double])
    case volatile(String)
    case committed(String)
    case transcribing
    case finished(String)
    case cancelled
    case failed(String)
}

struct OnboardingCaptureEnvelope: Equatable {
    let seq: UInt64
    let event: OnboardingCaptureEvent
}

typealias OnboardingCaptureSink = @MainActor (OnboardingCaptureEvent) -> Void
typealias OnboardingCaptureHandler = @MainActor (UUID, OnboardingCaptureCommand, OnboardingCaptureSink?) -> Void

@MainActor
struct OnboardingFlowView: View {
    @ObservedObject var controller: SettingsWindowController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    private let isStandalone: Bool
    private let showSavedBadge: Bool
    private let onDone: () -> Void

    @State private var furthestStep = OnboardingStep.intro
    @State private var activePreviewSessionID: UUID?
    @State private var previewSequence: UInt64 = 0
    @State private var previewEnvelope: OnboardingCaptureEnvelope?
    @State private var activePracticeSessionID: UUID?
    @State private var practiceState = PracticeState()
    @State private var pointerDown = false
    @State private var pointerPressSessionID: UUID?
    @State private var showHotkeyPopover = false
    @State private var didAutoConfigureLogin = false

    private var hasCompletedOnboarding: Bool {
        controller.defaults.bool(forKey: "hasCompletedOnboarding")
    }

    private var canContinuePractice: Bool {
        OnboardingStepProgressPolicy.canContinue(
            stepSatisfied: practiceState.progress.isComplete, hasCompletedOnboarding: hasCompletedOnboarding
        )
    }

    init(controller: SettingsWindowController, isStandalone: Bool, showSavedBadge: Bool = false, onDone: @escaping () -> Void) {
        self.controller = controller
        self.isStandalone = isStandalone
        self.showSavedBadge = showSavedBadge
        self.onDone = onDone
    }

    var body: some View {
        VStack(spacing: 0) {
            if isStandalone {
                chrome
                chromeSeparator
            }
            if controller.setupStep != .intro && controller.setupStep != .ready {
                stepper
                chromeSeparator
            }

            if controller.setupStep == .audio || controller.setupStep == .keyboard {
                screen
            } else {
                GeometryReader { geometry in
                    ScrollView {
                        screen
                            .padding(screenPadding)
                            .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .id(controller.setupStep)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .topTrailing) {
            if !isStandalone && showSavedBadge && (controller.setupStep == .intro || controller.setupStep == .ready) {
                savedBadge
                    .padding(.top, 10)
                    .padding(.trailing, 18)
            }
        }
        .ignoresSafeArea(.container, edges: isStandalone ? .top : [])
        .onAppear { enter(controller.setupStep) }
        .onChange(of: controller.setupStep) { _, step in
            if step != .audio {
                cancelPreview()
                previewEnvelope = nil
            }
            showHotkeyPopover = false
            controller.stopRecordingShortcut()
            cancelPractice()
            enter(step)
        }
        .onChange(of: showHotkeyPopover) { _, isPresented in
            if !isPresented { controller.stopRecordingShortcut() }
        }
        .onChange(of: controller.isRecordingShortcut) { _, recording in
            if recording {
                cancelPractice()
            } else if NSApp.isActive, controlActiveState == .key, practiceState.error == nil {
                armPractice()
            }
        }
        .onChange(of: controlActiveState) { _, state in
            if state != .key {
                cancelCapture()
            } else if controller.setupStep == .practice && practiceState.error == nil {
                armPractice()
            }
        }
        .onDisappear {
            controller.stopRecordingShortcut()
            showHotkeyPopover = false
            cancelCapture()
            previewEnvelope = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            controller.stopRecordingShortcut()
            showHotkeyPopover = false
            cancelCapture()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if controller.setupStep == .ready {
                controller.syncLoginItemStatus()
            }
            if controller.setupStep == .practice && controlActiveState == .key && practiceState.error == nil {
                armPractice()
            }
        }
    }

    private var screenPadding: EdgeInsets {
        switch controller.setupStep {
        case .intro:
            return EdgeInsets(top: 20, leading: 24, bottom: 27, trailing: 24)
        case .practice:
            return EdgeInsets(top: 20, leading: 34, bottom: 20, trailing: 34)
        default:
            return EdgeInsets(top: 28, leading: 34, bottom: 30, trailing: 34)
        }
    }

    private var chromeSeparator: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor).opacity(0.45))
            .frame(height: 1)
    }

    private var savedBadge: some View {
        Label("Saved", systemImage: "checkmark")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
    }

    private var chrome: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(minWidth: 78, maxWidth: .infinity, maxHeight: 1)

            HStack(spacing: 6) {
                appIcon.frame(width: 20, height: 20)
                Text("Rage Dictation")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color(nsColor: .labelColor))
            .fixedSize()

            HStack {
                Spacer(minLength: 8)
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                   !version.isEmpty {
                    Text("v\(version)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }
            .frame(minWidth: 78, maxWidth: .infinity)
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private var appIcon: some View {
        Group {
            if let icon = NSApp?.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "waveform.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color.accentColor)
            }
        }
        .accessibilityHidden(true)
    }

    private var stepper: some View {
        ZStack {
            Button {
                navigate(to: .intro)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Intro")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                stepPill(.audio, title: "Audio")
                Text("·")
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    .accessibilityHidden(true)
                stepPill(.keyboard, title: "Keyboard")
                Text("·")
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    .accessibilityHidden(true)
                stepPill(.practice, title: "Try It")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Setup steps")

            if !isStandalone && showSavedBadge {
                savedBadge
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private func stepPill(_ step: OnboardingStep, title: String) -> some View {
        let selected = controller.setupStep == step
        let reachable = OnboardingStepProgressPolicy.canNavigate(
            to: step, furthestStep: furthestStep, hasCompletedOnboarding: hasCompletedOnboarding
        )
        return Button {
            navigate(to: step)
        } label: {
            Text("\(step.rawValue) \(title)")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
                .foregroundStyle(selected ? Color.accentColor : Color(nsColor: .secondaryLabelColor))
                .background(
                    selected ? Color.accentColor.opacity(0.13) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!reachable)
        .opacity(reachable ? 1 : 0.55)
    }

    @ViewBuilder
    private var screen: some View {
        switch controller.setupStep {
        case .intro:
            VStack(spacing: 23) {
                OnboardingLaunchFilm()
                VStack(spacing: 18) {
                    Text("Press. Speak. Rage.")
                        .font(.system(size: 29, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Button("Get Started") {
                        navigate(to: .audio)
                    }
                    .buttonStyle(OnboardingButtonStyle(.primary, large: true))
                }
                .padding(.bottom, 4)
            }
        case .audio:
            OnboardingAudioView(
                controller: controller,
                previewEnvelope: previewEnvelope,
                onRetry: startPreview,
                onCancelPreview: {
                    cancelPreview()
                    previewEnvelope = nil
                },
                onBack: { navigate(to: .intro) },
                onContinue: { navigate(to: .keyboard) }
            )
        case .keyboard:
            OnboardingKeyboardView(
                controller: controller,
                onBack: { navigate(to: .audio) },
                onContinue: { navigate(to: .practice) }
            )
        case .practice:
            practice
        case .ready:
            ready
        }
    }

    private var practice: some View {
        VStack(spacing: 0) {
            practiceChecklist
                .padding(.bottom, 10)

            OnboardingTerminal(title: "~/projects/my-app — zsh", onClear: clearPractice) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(practiceState.committedPhrases.indices, id: \.self) { index in
                                terminalPrompt(practiceState.committedPhrases[index])
                            }
                            terminalPrompt(practiceState.liveText, cursor: true)
                                .id("currentPrompt")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 21)
                        .padding(.vertical, 17)
                    }
                    .accessibilityLabel("Simulated terminal")
                    .onChange(of: practiceState.committedPhrases) { _, _ in
                        proxy.scrollTo("currentPrompt", anchor: .bottom)
                    }
                    .onChange(of: practiceState.liveText) { _, _ in
                        proxy.scrollTo("currentPrompt", anchor: .bottom)
                    }
                }
                .frame(height: 155)
            }

            ZStack {
                Color.clear
                if practiceState.phase != .idle {
                    DictationWaveformPill(
                        isHandsFree: practiceState.phase == .handsFree,
                        isTranscribing: practiceState.phase == .transcribing,
                        samples: practiceState.samples,
                        reduceMotion: reduceMotion
                    )
                }
            }
            .frame(height: 60)

            OnboardingPracticeControls(instruction: practiceInstruction, control: changeHotkeyButton)

            if let error = practiceState.error {
                HStack(spacing: 10) {
                    Text(error).foregroundStyle(Color(nsColor: .systemRed))
                    Button("Retry") { armPractice() }.buttonStyle(.link)
                }
                .font(.callout)
                .padding(.top, 4)
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button("Back") { navigate(to: .keyboard) }
                    .buttonStyle(OnboardingButtonStyle(.native))
                Spacer()
                Button("Continue") { navigate(to: .ready) }
                    .buttonStyle(OnboardingButtonStyle(canContinuePractice ? .primary : .native))
                    .disabled(!canContinuePractice)
            }
            .padding(.top, 20)
        }
    }

    private var changeHotkeyButton: some View {
        Button("Change Hotkey") { showHotkeyPopover = true }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .pointingHandCursor()
            .popover(isPresented: $showHotkeyPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(HotkeyPreset.allCases, id: \.self) { preset in
                        Button {
                            selectPracticeHotkey(.preset(preset))
                        } label: {
                            HStack {
                                Text(preset.displayName)
                                Spacer()
                                if controller.hotkeyBinding == .preset(preset) {
                                    Image(systemName: "checkmark")
                                        .accessibilityLabel("Selected")
                                }
                            }
                        }
                        .pointingHandCursor()
                    }
                    Divider()
                    Button(controller.isRecordingShortcut ? "Press a key… (Esc to cancel)" : "Record Shortcut…") {
                        if controller.isRecordingShortcut {
                            controller.stopRecordingShortcut()
                        } else {
                            controller.startRecordingShortcut()
                        }
                    }
                    .pointingHandCursor()
                    if !controller.hotkeyBinding.isDefault {
                        Button("Reset to Default") { selectPracticeHotkey(.default) }
                            .pointingHandCursor()
                    }
                }
                .padding(12)
                .frame(minWidth: 225)
                .fixedSize()
            }
    }

    private func selectPracticeHotkey(_ binding: HotkeyBinding) {
        controller.setHotkey(binding)
        showHotkeyPopover = false
    }

    private var practiceChecklist: some View {
        HStack(spacing: 10) {
            practiceModeChip("1 Hold \(controller.hotkeyBinding.displayName)", complete: practiceState.progress.completedHoldToTalk)
            practiceModeChip("2 Double-press hands-free", complete: practiceState.progress.completedHandsFree)
        }
    }

    private func practiceModeChip(_ title: String, complete: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: complete ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(complete ? Color(nsColor: .systemGreen) : Color(nsColor: .tertiaryLabelColor))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(complete ? Color(nsColor: .labelColor) : Color(nsColor: .secondaryLabelColor))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            complete ? Color(nsColor: .systemGreen).opacity(0.14) : Color(nsColor: .quaternaryLabelColor).opacity(0.25),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(complete ? "Completed" : "Not completed")
    }

    private func terminalPrompt(_ text: String, cursor: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("❯").foregroundStyle(onboardingLime)
                .accessibilityHidden(true)
            if cursor && !reduceMotion {
                TimelineView(.periodic(from: .now, by: 0.55)) { context in
                    let visible = Int(context.date.timeIntervalSinceReferenceDate / 0.55) % 2 == 0
                    let caret = Text("▌").foregroundColor(visible ? onboardingLime : .clear)
                    Text("\(text)\(caret)")
                }
                .accessibilityLabel(text)
            } else if cursor {
                let caret = Text("▌").foregroundColor(onboardingLime)
                Text("\(text)\(caret)")
                    .accessibilityLabel(text)
            } else {
                Text(text)
            }
        }
    }

    private var practiceInstruction: some View {
        OnboardingPracticeInstruction(
            phase: practiceState.phase,
            promptStage: practiceState.progress.promptStage,
            pointerDown: pointerDown,
            keycap: practiceKeycap,
            onFinish: { sendPractice(.finish) }
        )
    }

    private var practiceKeycap: some View {
        OnboardingKeycap(
            label: controller.hotkeyBinding.displayName,
            pressed: pointerDown || practiceState.phase == .hold,
            dark: false
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in pointerPressed() }
                .onEnded { _ in pointerReleased() }
        )
        .focusable()
        .onKeyPress(.space, phases: [.down, .up]) { press in
            if press.phase == .down { pointerPressed() } else { pointerReleased() }
            return .handled
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(controller.hotkeyBinding.displayName)
        .accessibilityHint(practiceState.phase == .idle ? "Activates dictation practice" : "Finishes dictation practice")
        .accessibilityAction {
            switch practiceState.phase {
            case .idle:
                armPractice()
                sendPractice(.press)
            case .hold, .handsFree:
                sendPractice(.finish)
            case .transcribing:
                break
            }
        }
    }

    private var ready: some View {
        VStack(spacing: 12) {
            appIcon
                .frame(width: 88, height: 88)
                .shadow(color: onboardingLime.opacity(0.35), radius: 15)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color(red: 0.145, green: 0.514, blue: 0.294), in: Circle())
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .accessibilityHidden(true)
                }
                .padding(.bottom, 9)

            Text("Ready to Rage")
                .font(.system(size: 30, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Close this window to get started.")
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            VStack(spacing: 6) {
                Toggle("Start at login", isOn: Binding(
                    get: { controller.loginItemStatus == .enabled || controller.loginItemStatus == .requiresApproval },
                    set: { controller.setLoginItemEnabled($0) }
                ))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13, weight: .medium))
                    .pointingHandCursor()
                if let loginItemError = controller.loginItemError {
                    HStack(spacing: 5) {
                        Text(loginItemError)
                            .foregroundStyle(Color(nsColor: .systemRed))
                        loginSettingsLink
                    }
                    .font(.system(size: 12))
                } else if controller.loginItemStatus == .requiresApproval {
                    HStack(spacing: 5) {
                        Text("Needs approval in macOS Login Items ·")
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        loginSettingsLink
                    }
                    .font(.system(size: 12))
                }
            }
            .padding(.top, 8)
            if !isStandalone {
                Button("Done", action: onDone)
                    .buttonStyle(OnboardingButtonStyle(.primary))
                    .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
    }

    private var loginSettingsLink: some View {
        Button("Open Settings…") { controller.openLoginItemsSettings() }
            .buttonStyle(.link)
    }

    private func navigate(to step: OnboardingStep) {
        guard step != controller.setupStep else { return }
        cancelCapture()
        controller.setupStep = step
    }

    private func enter(_ step: OnboardingStep) {
        if OnboardingStepProgressPolicy.shouldLockSteps(hasCompletedOnboarding: hasCompletedOnboarding),
           step.rawValue > furthestStep.rawValue {
            furthestStep = step
        }
        if step == .practice { armPractice() }
        if step == .ready {
            controller.syncLoginItemStatus()
            if isStandalone && !didAutoConfigureLogin {
                didAutoConfigureLogin = true
                if controller.loginItemStatus == .notRegistered || controller.loginItemStatus == .notFound {
                    controller.setLoginItemEnabled(true, openSettingsOnApproval: false)
                }
            }
        }
    }

    private func startPreview() {
        guard controller.setupStep == .audio else { return }
        cancelPreview()
        previewEnvelope = nil
        let sessionID = UUID()
        activePreviewSessionID = sessionID
        controller.onboardingCapture(sessionID, .startPreview) { event in
            guard activePreviewSessionID == sessionID, controller.setupStep == .audio else { return }
            previewSequence += 1
            previewEnvelope = OnboardingCaptureEnvelope(seq: previewSequence, event: event)
            switch event {
            case .finished, .cancelled, .failed:
                activePreviewSessionID = nil
            default:
                break
            }
        }
    }

    private func cancelPreview() {
        guard let sessionID = activePreviewSessionID else { return }
        activePreviewSessionID = nil
        previewSequence += 1
        previewEnvelope = OnboardingCaptureEnvelope(seq: previewSequence, event: .cancelled)
        controller.onboardingCapture(sessionID, .cancel, nil)
    }

    private func armPractice() {
        guard activePracticeSessionID == nil, controller.setupStep == .practice, !controller.isRecordingShortcut else { return }
        practiceState.error = nil
        let sessionID = UUID()
        activePracticeSessionID = sessionID
        controller.onboardingCapture(sessionID, .armPractice) { event in
            guard activePracticeSessionID == sessionID, controller.setupStep == .practice else { return }
            practiceState.receive(event)
            if case .failed = event {
                activePracticeSessionID = nil
            }
        }
    }

    private func cancelPractice() {
        let sessionID = activePracticeSessionID
        activePracticeSessionID = nil
        pointerDown = false
        pointerPressSessionID = nil
        practiceState.resetCapture()
        if let sessionID {
            controller.onboardingCapture(sessionID, .cancel, nil)
        }
    }

    private func cancelCapture() {
        cancelPreview()
        cancelPractice()
    }

    private func clearPractice() {
        cancelPractice()
        practiceState.clearTranscript()
        armPractice()
    }

    private func sendPractice(_ command: OnboardingCaptureCommand) {
        guard let sessionID = activePracticeSessionID else { return }
        controller.onboardingCapture(sessionID, command, nil)
    }

    private func pointerPressed() {
        guard !pointerDown, practiceState.phase != .transcribing else { return }
        pointerDown = true
        armPractice()
        if practiceState.phase == .handsFree {
            sendPractice(.finish)
        } else if let sessionID = activePracticeSessionID {
            pointerPressSessionID = sessionID
            sendPractice(.press)
        }
    }

    private func pointerReleased() {
        pointerDown = false
        let pressedSessionID = pointerPressSessionID
        pointerPressSessionID = nil
        guard let pressedSessionID, pressedSessionID == activePracticeSessionID else { return }
        sendPractice(.release)
    }
}

struct OnboardingPracticeInstruction<Keycap: View>: View {
    let phase: OnboardingWavePhase
    let promptStage: OnboardingPracticeProgress.PromptStage
    let pointerDown: Bool
    let keycap: Keycap
    let onFinish: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            switch phase {
            case .hold:
                if pointerDown { keycap }
                Text("Let go to finish")
            case .handsFree:
                keycap
                Button("Tap once to finish", action: onFinish)
                    .buttonStyle(.link)
            case .transcribing:
                Text("").accessibilityHidden(true)
            case .idle:
                switch promptStage {
                case .holdToTalk:
                    Text("Press and hold")
                    keycap
                    Text("to talk")
                case .handsFree:
                    Text("Great job! Now double-press")
                    keycap
                    Text("for hands-free")
                case .complete:
                    Text("Great job! You've mastered both modes.")
                }
            }
        }
    }
}

enum OnboardingWavePhase {
    case idle, hold, handsFree, transcribing
}

private struct PracticeState {
    var phase = OnboardingWavePhase.idle
    var samples: [Double] = []
    var committedPhrases: [String] = []
    var liveText = ""
    var error: String?
    var progress = OnboardingPracticeProgress()
    private var currentTakeHandsFree = false
    private var activeTakeIndex: Int?
    private var activeTakeSegments: [String] = []

    mutating func receive(_ event: OnboardingCaptureEvent) {
        switch event {
        case .listening(let handsFree):
            phase = handsFree ? .handsFree : .hold
            currentTakeHandsFree = handsFree
            error = nil
        case .waveform(let samples):
            self.samples = samples
        case .volatile(let text):
            liveText = text
        case .committed(let text):
            mergeSegment(text)
            liveText = ""
        case .transcribing:
            phase = .transcribing
        case .finished(let text):
            let finalText = finalizeTake(text)
            progress.recordCompletedTake(handsFree: currentTakeHandsFree, text: finalText)
            resetCapture()
        case .cancelled:
            resetCapture()
        case .failed(let message):
            resetCapture()
            error = message
        }
    }

    mutating func clearTranscript() {
        committedPhrases = []
        liveText = ""
        activeTakeIndex = nil
        activeTakeSegments = []
    }

    mutating func resetCapture() {
        phase = .idle
        samples = []
        liveText = ""
        currentTakeHandsFree = false
        activeTakeIndex = nil
        activeTakeSegments = []
    }

    private mutating func mergeSegment(_ raw: String) {
        let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !piece.isEmpty else { return }
        if activeTakeSegments.last != piece {
            activeTakeSegments.append(piece)
        }
        let joined = activeTakeSegments.joined(separator: " ")
        if let index = activeTakeIndex, committedPhrases.indices.contains(index) {
            committedPhrases[index] = joined
        } else {
            activeTakeIndex = committedPhrases.count
            committedPhrases.append(joined)
        }
    }

    private mutating func finalizeTake(_ raw: String) -> String {
        let final = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let committed = activeTakeSegments.joined(separator: " ")
        if !final.isEmpty {
            if let index = activeTakeIndex, committedPhrases.indices.contains(index) {
                if final.hasPrefix(committed) || final.count >= committed.count {
                    committedPhrases[index] = final
                    return final
                }
                return committed
            }
            activeTakeIndex = committedPhrases.count
            activeTakeSegments = [final]
            committedPhrases.append(final)
            return final
        }
        return committed
    }
}

enum OnboardingButtonVariant {
    case primary
    case native
}

struct OnboardingButtonStyle: ButtonStyle {
    let variant: OnboardingButtonVariant
    let large: Bool

    init(_ variant: OnboardingButtonVariant, large: Bool = false) {
        self.variant = variant
        self.large = large
    }

    func makeBody(configuration: Configuration) -> some View {
        OnboardingButtonBody(
            configuration: configuration,
            variant: variant,
            large: large
        )
    }

    private struct OnboardingButtonBody: View {
        let configuration: Configuration
        let variant: OnboardingButtonVariant
        let large: Bool

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let cornerRadius: CGFloat = large ? 11 : 9
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            configuration.label
                .font(.system(size: large ? 14 : 13, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .padding(.horizontal, 15)
                .padding(.vertical, 6)
                .frame(minWidth: large ? 150 : 86, minHeight: large ? 39 : 34)
                .background(backgroundView(shape: shape))
                .overlay(borderView(shape: shape))
                .shadow(
                    color: shadowColor,
                    radius: variant == .primary && isEnabled ? 2 : 1,
                    x: 0,
                    y: 1
                )
                .opacity(isEnabled ? 1 : 0.68)
                .scaleEffect(configuration.isPressed && isEnabled ? 0.985 : 1)
                .offset(y: configuration.isPressed && isEnabled ? 1 : 0)
        }

        private var foregroundColor: Color {
            if !isEnabled { return Color(nsColor: .secondaryLabelColor) }
            if variant == .primary { return .white }
            return Color(nsColor: .labelColor)
        }

        @ViewBuilder
        private func backgroundView(shape: RoundedRectangle) -> some View {
            if !isEnabled {
                shape.fill(colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.048))
            } else if variant == .primary {
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.086, green: 0.529, blue: 0.973),
                            Color(red: 0.0, green: 0.384, blue: 0.831)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            } else {
                shape.fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(red: 0.337, green: 0.345, blue: 0.376), Color(red: 0.294, green: 0.302, blue: 0.333)]
                            : [Color.white, Color(red: 0.973, green: 0.973, blue: 0.980)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }

        @ViewBuilder
        private func borderView(shape: RoundedRectangle) -> some View {
            if !isEnabled {
                shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
            } else if variant == .primary {
                ZStack {
                    shape.strokeBorder(Color.black.opacity(0.13), lineWidth: 1)
                    shape.inset(by: 0.75).strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center),
                        lineWidth: 1
                    )
                }
            } else {
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.16),
                    lineWidth: 1
                )
            }
        }

        private var shadowColor: Color {
            guard isEnabled else { return .clear }
            if variant == .primary { return Color(red: 0, green: 0.184, blue: 0.502).opacity(0.2) }
            return Color.black.opacity(colorScheme == .dark ? 0.2 : 0.05)
        }
    }
}

private let onboardingLime = Color(red: 0.82, green: 0.96, blue: 0.45)

private struct OnboardingTerminal<Content: View>: View {
    let title: String
    var onClear: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))

                HStack(spacing: 5) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { color in
                        Circle().fill(color.opacity(0.85)).frame(width: 9, height: 9)
                    }
                    Spacer()
                    if let onClear {
                        Button("Clear", action: onClear)
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.80))
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 35)
            .background(Color(white: 0.16))

            content()
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(.white.opacity(0.92))
        }
        .background(Color(red: 0.075, green: 0.095, blue: 0.1))
        .clipShape(.rect(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
    }
}

struct OnboardingKeycap: View {
    let label: String
    let pressed: Bool
    let dark: Bool

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(dark ? (pressed ? onboardingLime : .white.opacity(0.85)) : Color(nsColor: .labelColor))
            .padding(.horizontal, 9)
            .frame(minHeight: 27)
            .background(background, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(border, lineWidth: pressed ? 1.5 : 1))
            .offset(y: pressed ? 1 : 0)
    }

    private var background: Color {
        if dark { return pressed ? Color(red: 0.23, green: 0.29, blue: 0.15) : Color(white: 0.17) }
        return pressed ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlBackgroundColor)
    }

    private var border: Color {
        if dark { return pressed ? onboardingLime.opacity(0.5) : .white.opacity(0.25) }
        return pressed ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor)
    }
}

struct DictationWaveformPill: View {
    let isHandsFree: Bool
    let isTranscribing: Bool
    let samples: [Double]
    let reduceMotion: Bool

    var body: some View {
        let activeHandsFree = isHandsFree && !isTranscribing
        let barColor = activeHandsFree ? Color(nsColor: .systemGreen) : Color.white
        Group {
            if isTranscribing {
                Text("Transcribing…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white)
            } else {
                HStack(spacing: 3) {
                    ForEach(0..<24, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(barColor)
                            .frame(width: 3, height: barHeight(at: index))
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .frame(width: 168, height: 44)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.1, alpha: 0.88)), in: Capsule())
        .overlay {
            if activeHandsFree {
                Capsule()
                    .strokeBorder(Color(nsColor: .systemGreen).opacity(0.9), lineWidth: 1.5)
            }
        }
        .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
        .animation(reduceMotion ? nil : .linear(duration: 0.07), value: samples)
    }

    private func barHeight(at index: Int) -> CGFloat {
        if reduceMotion {
            return 2 + 10 * sin(.pi * (Double(index) + 0.5) / 24)
        }
        guard !samples.isEmpty else { return 2 }
        let sample = samples[index * samples.count / 24]
        return sample.isFinite ? 2 + 24 * min(1, max(0, sample)) : 2
    }
}

private struct OnboardingLaunchFilm: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    private let phrase = "Find the race in the worker pool, patch it, and run the focused tests."

    var body: some View {
        Group {
            if reduceMotion {
                frame(at: 6.2)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    frame(at: max(0, context.date.timeIntervalSince(start)).truncatingRemainder(dividingBy: 8))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A developer holds Right Command and dictates a prompt into Terminal. The speech stays on the Mac.")
    }

    private func frame(at time: TimeInterval) -> some View {
        let holding = time >= 1.2 && time < 5.65
        let transcribing = time >= 5.65 && time < 6.2
        let progress = min(1, max(0, (time - 1.2) / 4.15))
        let words = phrase.split(separator: " ")
        let prompt = words.prefix(Int(Double(words.count) * progress)).joined(separator: " ")

        return VStack(spacing: 0) {
            OnboardingTerminal(title: "~/projects/acme — zsh") {
                Text(prompt)
                    .opacity(min(1, (8 - time) / 0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 21)
                    .padding(.vertical, 17)
            }
            .frame(maxWidth: 630)

            ZStack {
                Color.clear
                if holding || transcribing {
                    DictationWaveformPill(
                        isHandsFree: false,
                        isTranscribing: transcribing,
                        samples: holding ? filmSamples(at: time) : [],
                        reduceMotion: false
                    )
                }
            }
            .frame(height: 60)
        }
        .padding(.top, 20)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .frame(height: 320)
        .background {
            RadialGradient(
                colors: [Color(red: 0.13, green: 0.20, blue: 0.16), Color(red: 0.06, green: 0.09, blue: 0.11)],
                center: UnitPoint(x: 0.62, y: 0.57),
                startRadius: 16,
                endRadius: 440
            )
        }
        .overlay(alignment: .bottomTrailing) {
            OnboardingKeycap(label: "Right ⌘", pressed: holding, dark: true)
                .padding(14)
        }
        .clipShape(.rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 5)
    }

    private func filmSamples(at time: TimeInterval) -> [Double] {
        (0..<24).map { index in
            let i = Double(index)
            let phase = time * 14
            let envelope = pow(sin(.pi * (i + 0.5) / 24), 0.7)
            return envelope * abs(sin(i * 0.67 + phase) * cos(i * 0.29 - phase * 0.81))
        }
    }
}
