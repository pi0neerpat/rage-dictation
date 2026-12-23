import AppKit
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Equatable {
    case intro = 0
    case audio = 1
    case keyboard = 2
    case practice = 3
    case ready = 4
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

    init(controller: SettingsWindowController, isStandalone: Bool, showSavedBadge: Bool = false, onDone: @escaping () -> Void) {
        self.controller = controller
        self.isStandalone = isStandalone
        self.showSavedBadge = showSavedBadge
        self.onDone = onDone
    }

    var body: some View {
        VStack(spacing: 0) {
            chrome
            Divider()
            if controller.setupStep != .intro && controller.setupStep != .ready {
                stepper
                Divider()
            }

            if controller.setupStep == .audio || controller.setupStep == .keyboard {
                screen
            } else {
                GeometryReader { geometry in
                    ScrollView {
                        screen
                            .padding(.horizontal, 24)
                            .padding(.vertical, 20)
                            .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .id(controller.setupStep)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { enter(controller.setupStep) }
        .onChange(of: controller.setupStep) { _, step in
            if step != .audio {
                cancelPreview()
                previewEnvelope = nil
            }
            cancelPractice()
            enter(step)
        }
        .onChange(of: controlActiveState) { _, state in
            if state != .key {
                cancelCapture()
            } else if controller.setupStep == .practice && practiceState.error == nil {
                armPractice()
            }
        }
        .onDisappear {
            cancelCapture()
            previewEnvelope = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            cancelCapture()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if controller.setupStep == .practice && controlActiveState == .key && practiceState.error == nil {
                armPractice()
            }
        }
    }

    private var chrome: some View {
        ZStack {
            HStack(spacing: 6) {
                appIcon.frame(width: 20, height: 20)
                Text("Rage Dictation")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Color(nsColor: .labelColor))

            HStack(spacing: 8) {
                if !isStandalone && showSavedBadge {
                    Label("Saved", systemImage: "checkmark")
                }
                Spacer()
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                   !version.isEmpty {
                    Text("v\(version)").monospacedDigit()
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        }
        .padding(.horizontal, 18)
        .frame(height: 49)
        .background(Color(nsColor: .controlBackgroundColor))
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
                Label("Intro", systemImage: "chevron.left")
            }
            .buttonStyle(.link)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 5) {
                stepPill(.audio, title: "Audio")
                Text("·").accessibilityHidden(true)
                stepPill(.keyboard, title: "Keyboard")
                Text("·").accessibilityHidden(true)
                stepPill(.practice, title: "Try It")
            }
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Setup steps")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private func stepPill(_ step: OnboardingStep, title: String) -> some View {
        let selected = controller.setupStep == step
        let reached = step.rawValue <= furthestStep.rawValue
        return Button {
            navigate(to: step)
        } label: {
            Text("\(step.rawValue) \(title)")
                .fontWeight(selected ? .semibold : .medium)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? Color.accentColor : Color(nsColor: .secondaryLabelColor))
                .background(selected ? Color.accentColor.opacity(0.13) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!reached)
        .opacity(reached ? 1 : 0.55)
    }

    @ViewBuilder
    private var screen: some View {
        switch controller.setupStep {
        case .intro:
            VStack(spacing: 20) {
                OnboardingLaunchFilm()
                Text("Press. Speak. Rage.")
                    .font(.system(size: 29, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Button {
                    navigate(to: .audio)
                } label: {
                    Text("Get Started").frame(minWidth: 120)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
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
        VStack(spacing: 9) {
            OnboardingTerminal(title: "~/projects/my-app — zsh", onClear: clearPractice) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            terminalPrompt("claude")
                            Text("Claude Code").foregroundStyle(.white.opacity(0.64))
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
                .frame(height: 242)
            }

            OnboardingWavePill(
                phase: practiceState.phase,
                samples: practiceState.samples,
                reduceMotion: reduceMotion
            )
            .frame(height: 53)

            practiceInstruction
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(minHeight: 30)

            if let error = practiceState.error {
                HStack(spacing: 10) {
                    Text(error).foregroundStyle(Color(nsColor: .systemRed))
                    Button("Retry") { armPractice() }.buttonStyle(.link)
                }
                .font(.callout)
            }

            HStack {
                Spacer()
                if practiceState.committedPhrases.isEmpty {
                    Button("Continue") { navigate(to: .ready) }
                        .buttonStyle(.bordered)
                } else {
                    Button("Continue") { navigate(to: .ready) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
        }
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
        HStack(spacing: 4) {
            if practiceState.phase == .idle { Text("Press") }
            if practiceState.phase != .transcribing {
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
                .accessibilityAction {
                    pointerPressed()
                    pointerReleased()
                }
            }

            switch practiceState.phase {
            case .idle:
                Text("to talk, or double-tap for hands-free")
            case .hold:
                Text("Let go to finish")
            case .handsFree:
                Button("Tap once to finish") { sendPractice(.finish) }
                    .buttonStyle(.link)
            case .transcribing:
                Text("Finishing your dictation…")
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
                        .frame(width: 23, height: 23)
                        .background(Color(nsColor: .systemGreen), in: Circle())
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .accessibilityHidden(true)
                }
                .padding(.bottom, 7)

            Text("Ready to Rage.")
                .font(.system(size: 30, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Close this window to get started.")
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            if !isStandalone {
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func navigate(to step: OnboardingStep) {
        guard step != controller.setupStep else { return }
        cancelCapture()
        controller.setupStep = step
    }

    private func enter(_ step: OnboardingStep) {
        if step.rawValue > furthestStep.rawValue { furthestStep = step }
        if step == .practice { armPractice() }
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
        guard activePracticeSessionID == nil, controller.setupStep == .practice else { return }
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
        practiceState = PracticeState()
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

private enum OnboardingWavePhase {
    case idle, hold, handsFree, transcribing
}

private struct PracticeState {
    var phase = OnboardingWavePhase.idle
    var samples: [Double] = []
    var committedPhrases: [String] = []
    var liveText = ""
    var error: String?
    private var committedThisTake: [String] = []

    mutating func receive(_ event: OnboardingCaptureEvent) {
        switch event {
        case .listening(let handsFree):
            phase = handsFree ? .handsFree : .hold
            error = nil
        case .waveform(let samples):
            self.samples = samples
        case .volatile(let text):
            liveText = text
        case .committed(let text):
            append(text)
            liveText = ""
        case .transcribing:
            phase = .transcribing
        case .finished(let text):
            let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let committed = committedThisTake.joined(separator: " ")
            if committed.isEmpty {
                append(final)
            } else if final.hasPrefix(committed + " ") {
                append(String(final.dropFirst(committed.count)))
            } else if !committedThisTake.contains(final) && final != committed {
                append(final)
            }
            resetCapture()
        case .cancelled:
            resetCapture()
        case .failed(let message):
            resetCapture()
            error = message
        }
    }

    mutating func resetCapture() {
        phase = .idle
        samples = []
        liveText = ""
        committedThisTake = []
    }

    private mutating func append(_ text: String) {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        committedPhrases.append(phrase)
        committedThisTake.append(phrase)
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

private struct OnboardingKeycap: View {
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

private struct OnboardingWavePill: View {
    let phase: OnboardingWavePhase
    let samples: [Double]
    let reduceMotion: Bool

    var body: some View {
        let tint = phase == .handsFree ? Color.green : .white
        Group {
            if phase == .transcribing {
                Text("Transcribing…")
                    .font(.system(size: 14, weight: .medium))
            } else {
                HStack(spacing: 3) {
                    ForEach(0..<24) { index in
                        Capsule().frame(width: 3, height: barHeight(at: index))
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .foregroundStyle(tint.opacity(phase == .idle ? 0.23 : 1))
        .frame(width: 168, height: 44)
        .background(Color(white: 0.1).opacity(phase == .idle ? 0.52 : 0.92), in: Capsule())
        .overlay {
            Capsule().strokeBorder(tint.opacity(phase == .handsFree ? 0.9 : phase == .hold ? 0.72 : 0.1), lineWidth: 1.5)
        }
        .animation(reduceMotion ? nil : .linear(duration: 0.07), value: samples)
    }

    private func barHeight(at index: Int) -> CGFloat {
        guard phase != .idle else { return 2 }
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
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("❯").foregroundStyle(onboardingLime)
                    Text(prompt)
                }
                .opacity(min(1, (8 - time) / 0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 21)
                .padding(.vertical, 17)
            }
            .frame(maxWidth: 630)

            ZStack {
                Color.clear
                if holding || transcribing {
                    OnboardingWavePill(
                        phase: holding ? .hold : .transcribing,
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
        .frame(height: 306)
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
